import Foundation

/// The full-quality recording: every camera's best stream, kept as ordinary MP4 files that any player opens.
///
///     <folder>/<camera name>/<2026-12-01>/<camera name>-20261201T171105Z.mp4
///
/// A file holds up to ten minutes and is never added to after it is closed. Times in names are UTC, so that they
/// sort, and mean the same on every machine. Inside a file video is stored exactly as the camera sent it, a
/// self-contained piece per complete picture and what follows it, so a power cut costs at most the piece in hand.
///
/// The rules are the rolling recorder's (`Recording`), kept on purpose:
/// - each camera has a writing queue of its own, and only so much may wait for the disk: a slow or hung disk costs
///   recorded video, never the camera's connection;
/// - every failure to save is counted, logged and put in front of the user;
/// - the folder carries a marker file, and when the folder (a network share, usually) is not there nothing is
///   written anywhere else: recording stops and says so;
/// - the oldest video goes first, per camera by age and by size, and for all cameras when the disk runs low.
public final class Vault {

    /// How long and how much of one camera is kept. Zero means no limit of that kind.
    public struct Keep: Equatable {
        public var days: Double
        public var bytes: Int64
        public init(days: Double, bytes: Int64 = 0) { self.days = days; self.bytes = bytes }
    }

    /// One recorded file.
    public struct File: Equatable {
        public let camera: String
        public let start: Double
        public let url: URL
        public let bytes: Int64
    }

    public struct Health {
        public let camera: String
        public let pauses: Int
        public let longestPause: Double
        public let sourceJumps: Int
        public let hevcBreaks: Int
        public let shortFiles: Int
        public let dropped: Int
        public let errors: Int
        public let lastError: String
        public let lastErrorAt: Double
        public let lastWrite: Double
        public let files: Int
        public let bytes: Int64
        public let oldest: Double
    }

    public static let fileLength = 600.0
    /// The longest one picture is taken to last, by the camera's own clock (1/90000 s): five seconds, which lets a camera
    /// that sends a picture a second, or one every few, keep its true pace. A longer step is a jump, not a pace.
    static let longestPicture: UInt32 = 450_000
    static let markerName = ".camdwell-recordings"

    /// One camera's writer. The open file and what is being gathered for it belong to `q` alone; what others read
    /// is guarded by `lock`; how much is waiting for the disk by `pl`. None of the three is held with another.
    private final class Track {
        let name: String                          // the folder's name: the camera's, made safe for a file system
        let dir: URL
        let q: DispatchQueue
        let lock = NSLock()
        var files = [File]()                      // closed and open, oldest first
        var openURL: URL?                         // the file being written, if any: never cleared out
        var sourceJumps = 0
        var hevcBreaks = 0
        var shortFiles = 0
        var errors = 0
        var lastError = ""
        var lastErrorAt = 0.0
        var lastWrite = 0.0
        var said = 0.0
        let pl = NSLock()
        var pending = 0
        var skipping = false
        var pauses = 0
        var longestPause = 0.0
        var previousArrival: Double?
        var dropped = 0
        var lastSeen = 0.0
        // the writing queue's own
        var want: (RTSPClient.Codec, [Data])?
        var wantSound: AudioFormat?
        var video: VideoTrack?                    // what the open file was started with
        var inband = [Data]()                     // the camera's sets now, when they are not the ones the file began with
        var sent = [Data]()                       // the sets the pictures written last go with
        var sound: AudioFormat?
        var fh: FileHandle?
        var url: URL?
        var fileStart = 0.0                       // server clock at the open file's first picture
        var size: Int64 = 0
        var seq: UInt32 = 1
        var videoTime: UInt64 = 0                 // 1/90000 s from the start of the file
        var writtenTo: UInt64 = 0                 // where the last picture that reached the file ends, the same way
        var soundTime: UInt64 = 0                 // samples from the start of the file
        var group = [FMP4.Picture]()              // the piece being gathered: a complete picture and what follows
        var groupAt = 0.0
        var pace = 1.0                            // this machine's seconds for each second of the camera's clock
        var paced = 0                             // how many pieces the pace has been measured over
        var groupBytes = 0
        var packets = [Data]()
        var lastArrival: Double?
        var recoveryUntil: Double?
        var lastRTP: UInt32?
        var recoveryBegan = 0.0
        var recoveryRest = 0.0                    // after a recovery that led nowhere, none before this
        var awaitingKey = false
        var synced = 0.0
        var retryAt = 0.0                         // after a failure, no new file is tried before this
        var mid = false                           // a piece was cut off for being too long: what follows carries on without a complete picture
        var cut = false                           // the file was ended with no complete picture to start the next: pictures are being let go

        init(_ name: String, _ dir: URL) {
            self.name = name; self.dir = dir
            q = DispatchQueue(label: "vault.write." + name, qos: .utility)
        }
    }

    // Locks: `sl` (the folder and what is said about it), `ol` (the listener) and a track's `pl` are each taken
    // alone. `tl` (the tracks) may be held while a track's `lock` is taken, never the other way about, and never
    // with `sl`.
    private let sl = NSLock()
    private var root: URL
    private var expectMarker: Bool
    private var isAvailable = false
    private var stopped = false               // told to stop: nothing more is taken in
    private var theNotice = ""
    private var trouble = ""
    private var troubleAt = 0.0
    private let tl = NSLock()
    private let el = NSLock()
    private var ends = [URL: Double]()            // where closed files end; guarded by `el`
    private var tracks = [String: Track]()        // by camera id
    private var names = [String: String]()        // camera id -> folder name
    private var keeps = [String: Keep]()
    private var latest = [String: (RTSPClient.Codec, [Data])]()      // what each camera last announced, whatever folder it is written to
    private var latestSound = [String: AudioFormat]()
    private var standard = Keep(days: 5)
    private let ol = NSLock()
    private var listener: ((Bool, String) -> Void)?
    private let work = DispatchQueue(label: "vault.housekeeping", qos: .utility)
    private let tell = DispatchQueue(label: "vault.state", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let clock: () -> Double

    /// How much video of one camera may wait for a slow disk before pictures are let go instead (bytes).
    public var buffer = 48_000_000
    /// What is kept of a camera that has no rule of its own.
    public var keepDefault: Keep {
        get { tl.lock(); defer { tl.unlock() }; return standard }
        set { tl.lock(); standard = newValue; tl.unlock() }
    }
    /// For tests: called on the writing queue before each file operation ("open", "write", "delete").
    var fault: ((String, String) throws -> Void)?

    public var available: Bool { sl.lock(); defer { sl.unlock() }; return isAvailable && !stopped }
    public var notice: String { sl.lock(); defer { sl.unlock() }; return theNotice }
    public var folder: URL { sl.lock(); defer { sl.unlock() }; return root }
    /// Told whenever `available` or `notice` changes, on a queue of the vault's own.
    public var onState: ((Bool, String) -> Void)? {
        get { ol.lock(); defer { ol.unlock() }; return listener }
        set { ol.lock(); listener = newValue; ol.unlock() }
    }
    /// True once the folder holds its marker: the caller remembers that, and says so next time (`usedBefore`).
    public var markerFound: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(Vault.markerName).path) }
    /// Free and total space where the recording goes, as last measured (every half minute): asking never waits on the disk.
    public var space: (free: Int64, total: Int64) { sl.lock(); defer { sl.unlock() }; return measured }
    private var measured: (free: Int64, total: Int64) = (0, 0)
    /// The number the system gives the disk the folder is on, as last measured (0: not known). Two folders with the
    /// same number are on one disk: a folder meant for a share that is not connected has the number of the disk under it.
    public var disk: Int { sl.lock(); defer { sl.unlock() }; return device }
    private var device = 0
    public static func disk(of u: URL) -> Int {
        ((try? FileManager.default.attributesOfFileSystem(forPath: u.path))?[.systemNumber] as? NSNumber)?.intValue ?? 0
    }

    /// `usedBefore`: this folder has held the recording before, so its marker must be there, or the disk is not.
    /// The folder is looked at in the background: a share that is slow to answer, or not mounted yet, never holds up
    /// whoever makes the vault (the server, as it starts). Until it has been found, nothing is recorded (`available`
    /// is false); it is looked for again every half minute. `clock`, `housekeeping` and `wait` are for tests.
    /// `onState` is set before the folder is first looked at, so its first answer is never missed.
    public init(folder: URL, usedBefore: Bool, clock: @escaping () -> Double = { Date().timeIntervalSince1970 }, housekeeping: Bool = true, wait: Bool = false,
                onState: ((Bool, String) -> Void)? = nil) {
        root = folder
        expectMarker = usedBefore
        self.clock = clock
        listener = onState
        if wait { work.sync { self.look() } } else { work.async { [weak self] in self?.look() } }
        guard housekeeping else { return }
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now() + 20, repeating: 30)
        t.setEventHandler { [weak self] in self?.housekeeping() }
        t.resume()
        timer = t
    }

    deinit { timer?.cancel() }

    // MARK: the folder

    /// Whether the folder is there to be written to. A folder that was used before must still hold its marker:
    /// the empty mount point a missing share leaves behind is not the share.
    private func reachable() -> Bool {
        sl.lock(); let r = root, expect = expectMarker; sl.unlock()
        let fm = FileManager.default
        let mark = r.appendingPathComponent(Vault.markerName).path
        if expect { return fm.fileExists(atPath: mark) && fm.isWritableFile(atPath: r.path) }
        guard (try? fm.createDirectory(at: r, withIntermediateDirectories: true)) != nil, fm.isWritableFile(atPath: r.path) else { return false }
        if !fm.fileExists(atPath: mark) { fm.createFile(atPath: mark, contents: Data("Camdwell keeps its full-quality recording in this folder.\n".utf8)) }
        guard fm.fileExists(atPath: mark) else { return false }
        sl.lock(); if root == r { expectMarker = true }; sl.unlock()
        return true
    }

    private static let gone = "The disk chosen for full-quality recordings is not connected, so nothing is being recorded in full quality. Connect it, or choose another place in Settings."

    /// Notices the folder appearing or going. Housekeeping queue only.
    private func look() {
        let ok = reachable()
        sl.lock(); let was = isAvailable; sl.unlock()
        var found = [[File]]()
        if ok, !was {
            found = scan()
            let sp = Vault.space(folder)
            let dev = Vault.disk(of: folder)
            sl.lock(); measured = sp; device = dev; sl.unlock()
        }
        if !ok, was {
            sl.lock(); measured = (0, 0); device = 0; sl.unlock()            // nothing is known about a disk that is not there
            tl.lock(); let all = Array(tracks.values); tl.unlock()
            for t in all { t.q.async { self.shut(t) } }
        }
        setState(available: ok, notice: ok ? (was ? notice : "") : Vault.gone)
        if !found.isEmpty { warm(found) }
    }

    private func setState(available a: Bool, notice n: String) {
        sl.lock()
        let changed = a != isAvailable || n != theNotice
        isAvailable = a; theNotice = n
        sl.unlock()
        if changed { tell.async { [weak self] in self?.onState?(a, n) } }
    }

    private func setNotice(_ n: String) {
        sl.lock()
        let changed = isAvailable && n != theNotice
        if changed { theNotice = n }
        sl.unlock()
        if changed { tell.async { [weak self] in self?.onState?(true, n) } }
    }

    /// When a file name says its video starts; nil for a name that is not one of ours.
    static func start(ofFileNamed n: String) -> Double? {
        guard n.hasSuffix("Z.mp4"), n.count >= 21 else { return nil }
        return moment(ofStamp: n.dropLast(4).suffix(16))                 // 20261201T171105Z
    }

    /// The moment a stamp such as 20261201T171105Z names (UTC); nil for anything that is not one.
    static func moment(ofStamp stamp: Substring) -> Double? {
        let c = Array(stamp.utf8)
        guard c.count == 16, c[8] == UInt8(ascii: "T") else { return nil }
        func num(_ a: Int, _ b: Int) -> Int? { Int(String(decoding: c[a..<b], as: UTF8.self)) }
        guard let y = num(0, 4), let mo = num(4, 6), let d = num(6, 8), let h = num(9, 11), let mi = num(11, 13), let s = num(13, 15),
              (1970...9999).contains(y), (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, s < 61 else { return nil }
        // days since 1970 (Howard Hinnant's civil-days arithmetic): no calendar, no time zone, the same everywhere
        let yy = mo <= 2 ? y - 1 : y
        let era = yy / 400, yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return Double((era * 146_097 + doe - 719_468) * 86_400 + h * 3600 + mi * 60 + s)
    }

    /// The date and time parts of a file's name for a moment: ("2026-12-01", "20261201T171105Z").
    static func stamp(_ t: Double) -> (day: String, time: String) {
        let secs = Int(t.rounded(.down))
        let days = Int((Double(secs) / 86_400).rounded(.down)), rem = secs - days * 86_400
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        func two(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        let ys = String(y)
        return ("\(ys)-\(two(m))-\(two(d))", "\(ys)\(two(m))\(two(d))T\(two(rem / 3600))\(two(rem % 3600 / 60))\(two(rem % 60))Z")
    }

    /// A camera's name as a folder name: nothing a file system or a share objects to, never empty, never hidden.
    public static func safe(_ name: String) -> String {
        var out = ""
        for ch in name.unicodeScalars {
            if "/\\:*?\"<>|".unicodeScalars.contains(ch) || ch.value < 32 || ch.value == 127 { out.append("-") } else { out.unicodeScalars.append(ch) }
        }
        if out.utf8.count > 80 { out = String(out.prefix(40)) }           // shortened first: the cut must not leave a space or a dot at the end
        out = out.trimmingCharacters(in: .whitespaces)
        while out.hasPrefix(".") { out.removeFirst() }
        while out.hasSuffix(".") || out.hasSuffix(" ") { out.removeLast() }
        return out.isEmpty ? "camera" : out
    }

    /// Finds what is already there: names and sizes only. Housekeeping queue only.
    private func scan() -> [[File]] {
        sl.lock(); let r = root; sl.unlock()
        let fm = FileManager.default
        var found = [String: [File]]()
        for dir in (try? fm.contentsOfDirectory(at: r, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true, !dir.lastPathComponent.hasPrefix(".") else { continue }
            var list = [File]()
            for day in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] where day.lastPathComponent.first?.isNumber == true {
                for f in (try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
                    let n = f.lastPathComponent
                    guard !n.hasPrefix("."), let s = Vault.start(ofFileNamed: n) else { continue }
                    list.append(File(camera: dir.lastPathComponent, start: s, url: f, bytes: Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)))
                }
            }
            found[dir.lastPathComponent] = list.sorted { $0.start < $1.start }
        }
        tl.lock()
        let old = tracks
        tracks = [:]
        orphans = [:]
        let claimed = Set(names.values)
        for (name, list) in found where !claimed.contains(name) {
            let t = Track(name, r.appendingPathComponent(name, isDirectory: true)); t.files = list
            orphans[name] = t                      // a camera that has gone, or has not said its name yet: still aged out
        }
        found_kept: do { pending = found.filter { claimed.contains($0.key) } }
        tl.unlock()
        for t in old.values { t.q.async { self.flush(t, nextRTP: nil); self.shut(t) } }
        let bytes = found.values.reduce(Int64(0)) { $0 + $1.reduce(0) { $0 + $1.bytes } }
        print(String(format: "vault: %.2f GB of full-quality video in %@ (%d cameras)", Double(bytes) / 1e9, r.path, found.count)); fflush(stdout)
        return Array(found.values)
    }
    private var orphans = [String: Track]()       // folders of cameras not (or no longer) being recorded; guarded by `tl`
    private var pending = [String: [File]]()      // what the scan found for cameras that are being recorded, by folder name; guarded by `tl`

    // MARK: cameras

    /// Says which cameras there are, what each is called and what is kept of it. A camera not named here is not
    /// recorded; one that is renamed carries on in a folder of its new name (the old folder ages out).
    public func cameras(_ list: [(id: String, name: String, keep: Keep?)]) {
        sl.lock(); let r = root; sl.unlock()
        tl.lock()
        var taken = Set<String>()
        var fresh = [String: String]()
        // Two cameras of one name do not share a folder (nor two whose names differ only in capitals: many shares
        // cannot tell those apart). Which of them keeps the plain name does not depend on the order they come in.
        // And a camera that already has its folder keeps it when another of the same name turns up.
        let had = names
        func settled(_ c: (id: String, name: String, keep: Keep?)) -> Bool {
            guard let cur = had[c.id] else { return false }
            let base = Vault.safe(c.name)
            return cur == base || cur == base + " (" + String(c.id.prefix(6)) + ")"
        }
        for c in list.sorted(by: { (settled($0) ? 0 : 1, $0.id) < (settled($1) ? 0 : 1, $1.id) }) {
            var n = settled(c) ? had[c.id]! : Vault.safe(c.name)
            if taken.contains(n.lowercased()) { n = Vault.safe(c.name) + " (" + String(c.id.prefix(6)) + ")" }
            taken.insert(n.lowercased()); fresh[c.id] = n
            keeps[c.id] = c.keep
        }
        for id in keeps.keys where fresh[id] == nil { keeps[id] = nil }
        for id in latest.keys where fresh[id] == nil { latest[id] = nil; latestSound[id] = nil }
        let moved = tracks.filter { fresh[$0.key] != $0.value.name }
        for (id, t) in moved {
            tracks[id] = nil
            if let had = orphans[t.name], had !== t {              // a name gone back to: what both hold is kept on the books
                had.lock.lock(); let theirs = had.files; had.lock.unlock()
                t.lock.lock(); t.files = (t.files + theirs).sorted { $0.start < $1.start }; t.lock.unlock()
            }
            orphans[t.name] = t
        }
        names = fresh
        // what was found on disk for a name no camera has any more is aged out like any camera that has gone
        let claimed = Set(fresh.values)
        for (n, had) in pending where !claimed.contains(n) {
            pending[n] = nil
            let t = orphans[n] ?? Track(n, r.appendingPathComponent(n, isDirectory: true))
            t.lock.lock(); t.files = (t.files + had).sorted { $0.start < $1.start }; t.lock.unlock()
            orphans[n] = t
        }
        tl.unlock()
        for t in moved.values { t.q.async { self.flush(t, nextRTP: nil); self.shut(t) } }       // what it had in hand is kept
    }

    private func track(_ id: String) -> Track? {
        sl.lock(); let r = root; sl.unlock()
        tl.lock(); defer { tl.unlock() }
        if let t = tracks[id] { return t }
        guard let n = names[id] else { return nil }
        let t = orphans.removeValue(forKey: n) ?? Track(n, r.appendingPathComponent(n, isDirectory: true))
        if let had = pending.removeValue(forKey: n) { t.lock.lock(); t.files = had; t.lock.unlock() }
        tracks[id] = t
        // A camera only announces its settings when it connects or changes them. A writer made later (the share
        // came back, the camera was renamed) is told what the camera last said, ahead of its pictures.
        let v = latest[id], a = latestSound[id]
        t.q.async { t.want = v; t.wantSound = a }
        return t
    }

    // MARK: writing

    private static func problem(_ why: String) -> NSError { NSError(domain: "Camdwell", code: 1, userInfo: [NSLocalizedDescriptionKey: why]) }

    private func failed(_ t: Track, _ what: String, _ error: Error?) {
        let now = clock()
        var why = error.map { ($0 as NSError).localizedDescription } ?? what
        if let e = error as NSError?, e.domain == NSPOSIXErrorDomain || e.domain == NSCocoaErrorDomain {
            let code = (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? e.code
            if code == Int(ENOSPC) || e.code == 640 { why = "the disk is full" }
        }
        t.lock.lock()
        t.errors += 1; t.lastError = why; t.lastErrorAt = now
        let say = now - t.said >= 30 || now < t.said
        if say { t.said = now }
        t.lock.unlock()
        if say { print("vault: could not save \(t.name) (\(what)): \(why)"); fflush(stdout) }
        sl.lock(); trouble = why; troubleAt = now; sl.unlock()
        setNotice("Camdwell could not save part of the full-quality recording (\(why)). Check the recording disk in Settings.")
    }

    private func queue(_ t: Track, bytes: Int, key: Bool, sound: Bool = false, _ job: @escaping () -> Void) {
        t.pl.lock()
        if t.skipping, key, t.pending <= buffer / 2 { t.skipping = false }
        var first = false
        if !t.skipping, t.pending + bytes > buffer { t.skipping = true; first = true }
        if t.skipping {
            if !sound { t.dropped += 1 }
            t.pl.unlock()
            if first { failed(t, "waiting", Vault.problem("the disk is too slow or not answering")) }
            return
        }
        t.pending += bytes
        t.pl.unlock()
        t.q.async {
            job()
            t.pl.lock(); t.pending -= bytes; t.pl.unlock()
        }
    }

    /// The video settings a camera has announced. They go with the pictures that follow them.
    public func params(_ id: String, _ codec: RTSPClient.Codec, _ sets: [Data]) {
        tl.lock(); latest[id] = (codec, sets); tl.unlock()
        guard !isStopped, let t = track(id) else { return }
        t.q.async { t.want = (codec, sets) }
    }

    /// The sound a camera sends (nil: none).
    public func sound(_ id: String, _ f: AudioFormat?) {
        tl.lock(); latestSound[id] = f; tl.unlock()
        guard !isStopped, let t = track(id) else { return }
        t.q.async { t.wantSound = f }
    }

    /// One picture, with the camera's own clock reading for it (1/90000 s, as RTP carries it).
    public func endSegment(_ id: String) {
        guard let t = track(id) else { return }
        t.pl.lock(); t.previousArrival = nil; t.pl.unlock()
        t.q.async { self.flush(t, nextRTP: nil); self.shut(t) }
    }

    public func append(_ id: String, _ nals: [Data], key: Bool, rtp: UInt32, at timestamp: Double? = nil) {
        guard available, let t = track(id) else { return }
        let now = timestamp ?? clock()
        t.pl.lock()
        if let previous = t.previousArrival, now - previous > 1 {
            t.pauses += 1
            t.longestPause = max(t.longestPause, now - previous)
        }
        t.previousArrival = now
        t.lastSeen = now
        t.pl.unlock()
        queue(t, bytes: nals.reduce(0) { $0 + $1.count + 4 }, key: key) { self.picture(t, nals, key, rtp, now) }
    }

    /// One packet of sound: a whole AAC frame, or G.711 bytes.
    public func appendAudio(_ id: String, _ payload: Data) {
        guard available, !payload.isEmpty, payload.count < 65536, let t = track(id) else { return }
        queue(t, bytes: payload.count, key: false, sound: true) {
            // sound is only kept beside pictures, and only sound of the kind the open file was started with
            guard t.fh != nil, !t.group.isEmpty, t.sound != nil, t.sound == t.wantSound else { return }
            t.packets.append(payload)
        }
    }

    private var isStopped: Bool { sl.lock(); defer { sl.unlock() }; return stopped }

    /// A missing RTP packet may damage a picture even with regular timestamps.
    public func hevcLoss(_ id: String) {
        guard let t = track(id) else { return }
        t.q.async { self.breakChain(t) }
    }

    /// Keep the intact prefix. No dependent pictures or orphaned audio may
    /// enter the next fragment. The writer keeps its place on the timeline.
    private func breakChain(_ t: Track) {
        guard t.fh != nil, !t.awaitingKey else { return }
        flush(t, nextRTP: nil)
        t.mid = false
        t.recoveryUntil = nil
        t.awaitingKey = true
        t.lock.lock(); t.hevcBreaks += 1; t.lock.unlock()
    }

    /// Writing queue only.
    private func picture(_ t: Track, _ nals: [Data], _ key: Bool, _ rtp: UInt32, _ now: Double) {
        // A stalled TCP stream can deliver seconds of intact pictures in a burst.
        // Exclude the affected groups from clock calibration. A discontinuous
        // source timestamp, or a backlog that persists, still needs realignment.
        if t.fh != nil, let previous = t.lastArrival, let last = t.lastRTP, !t.awaitingKey {
            let step = rtp &- last
            // A longer step alone is no sign of lost pictures: many cameras send
            // fewer while nothing moves. Only missing packets are (`hevcLoss`).
            if step > 90_000 && step < 0x8000_0000 {
                t.lock.lock(); t.sourceJumps += 1; t.lock.unlock()
                t.recoveryUntil = nil
            } else if now - previous > 0.25, now - previous <= 10, step <= 22_500 {
                // A link may stall again at once, or while the last stall is still being caught up.
                if t.recoveryUntil != nil {
                    t.recoveryUntil = min(now + 10, t.recoveryBegan + 30)
                } else if now >= t.recoveryRest || now < t.recoveryRest - 60 {
                    t.recoveryBegan = now
                    t.recoveryUntil = now + 10
                }
            }
        }
        if t.awaitingKey {
            guard key else { return }
            t.awaitingKey = false
            // Preserve missing source time even when buffered data catches up
            // inside one wall-clock tick. Ignore resets and implausible jumps.
            if let last = t.lastRTP {
                let span = rtp &- last
                if span > 3600, span <= 90_000 * 60 {
                    t.videoTime += UInt64(span - 3600)
                }
            }
        }
        t.lastArrival = now
        if let limit = t.recoveryUntil, now >= limit || now < t.fileStart {
            // It never caught up. A camera whose every complete picture comes late must not put the clock off for
            // good, so the clock is set by this machine's for a while.
            t.recoveryUntil = nil
            t.recoveryRest = now + 30
        }
        if key {
            t.cut = false
            flush(t, nextRTP: rtp, now: now)
            guard let w = t.want, let v = FMP4.track(w.0, w.1) else { shut(t); return }      // not understood: nothing is kept of it
            // Altered parameter sets alone do not end a file (some cameras alter one every few seconds): from then
            // on each complete picture carries the sets it goes with, in front of it, wherever they are not the
            // ones the file began with. A viewer may start at any complete picture and has what it needs.
            let changed = t.video.map { !$0.sameShape(as: v) } ?? true || t.sound != t.wantSound
            if t.fh == nil || changed || now - t.fileStart >= Vault.fileLength + (t.recoveryUntil == nil ? 0 : 15) || now < t.fileStart || t.size > 3_500_000_000 {
                shut(t)
                // a disk that has just refused is not asked again at once: a full disk must not be given a new
                // file for every complete picture
                if now >= t.retryAt || now < t.retryAt - 60 { open(t, v, now) }
            }
            guard t.fh != nil else { return }
            t.inband = t.video?.sets == v.sets ? [] : v.sets
            t.sent = v.sets
            // The camera's clock says how far apart pictures are; this machine's says where a piece belongs. The
            // two are kept together a little at a time as each piece is written (see `flush`). When they are a
            // second apart all the same (pictures were lost, the camera stood still), the piece is put where this
            // machine's clock says. Time in a file never runs backwards.
            let here = UInt64(max(0, now - t.fileStart) * 90_000)
            if t.recoveryUntil != nil && abs(Double(here) - Double(t.videoTime)) < 22_500 {
                t.recoveryUntil = nil
            }
            if t.recoveryUntil == nil && here > t.videoTime + 90_000 { t.videoTime = here }
            t.groupAt = now
            t.mid = false
        }
        // every piece starts on a complete picture, unless it carries on one that was cut for being too long
        guard t.fh != nil, key || !t.group.isEmpty || t.mid else {
            if t.cut { t.pl.lock(); t.dropped += 1; t.pl.unlock() }       // let go for want of a complete picture: counted
            return
        }
        if let last = t.lastRTP, !t.group.isEmpty {
            let d = rtp &- last
            t.group[t.group.count - 1].duration = d > 0 && d <= Vault.longestPicture ? d : 3600
        }
        t.lastRTP = rtp
        var whole = key && !t.inband.isEmpty ? t.inband + nals : nals
        // a camera may alter its sets between complete pictures too: the picture they first go with carries them
        if !key, let w = t.want, w.1 != t.sent, let had = t.video, let v = FMP4.track(w.0, w.1), had.sameShape(as: v) {
            whole = w.1 + nals
            t.sent = w.1; t.inband = had.sets == w.1 ? [] : w.1
        }
        t.group.append(FMP4.Picture(nals: whole, key: key, duration: 3600))
        t.groupBytes += whole.reduce(0) { $0 + $1.count + 4 }
        // a camera that sends no complete picture for a long while must not grow a piece without end
        // (cameras that save space send one only every minute or more): the piece is written as far as it has got, and
        // the pictures that follow carry on from it in the same file
        if t.group.count >= 1500 || t.groupBytes > 32_000_000 {
            flush(t, nextRTP: nil); t.mid = t.fh != nil
            // A file still has its limits when no complete picture comes to start the next one: it is ended, and
            // what follows is let go (and counted) until one does. A file may not outgrow what a share can hold.
            if t.fh != nil, t.size > 3_500_000_000 || now - t.fileStart > Vault.fileLength * 3 {
                shut(t); t.cut = true
                failed(t, "waiting", Vault.problem("the camera has sent no complete picture for a long while"))
            }
        }
    }

    /// Writes the piece in hand. Writing queue only.
    private func flush(_ t: Track, nextRTP: UInt32?, now: Double? = nil) {
        guard let fh = t.fh, !t.group.isEmpty else { t.group = []; t.packets = []; t.groupBytes = 0; return }
        if let n = nextRTP, let last = t.lastRTP {
            let d = n &- last
            t.group[t.group.count - 1].duration = d > 0 && d <= Vault.longestPicture ? d : 3600
        }
        // A camera's clock is never this machine's, and some cameras do not keep one at all: they number their
        // pictures as if they sent 25 a second whatever they really send. Left alone, the pictures fall behind the
        // true time (and behind the sound, which is counted in samples) until they are a second out, over and over.
        // So the recorder learns how fast the camera's clock really runs (`pace`: this machine's seconds per second
        // of the camera's, settled over many pieces because the moment a picture arrives wanders with the network),
        // makes every picture of a piece that much longer or shorter, and takes up an eighth of whatever difference
        // is left each time, a tenth of the piece at most.
        if let now, now >= t.fileStart, t.recoveryUntil == nil {
            let natural = Double(t.group.reduce(UInt64(0)) { $0 + UInt64($1.duration) })
            if !t.mid, natural > 9000, now > t.groupAt, t.groupAt >= t.fileStart {
                let seen = (now - t.groupAt) * 90_000 / natural
                // the first few pieces after a start are taken at their word, so a camera far from the mark is not
                // a second out while the measure settles
                if seen > 0.5, seen < 2 { t.paced += 1; t.pace += (seen - t.pace) / Double(min(t.paced, 8)) }
            }
            var wanted = natural * t.pace
            let apart = (now - t.fileStart) * 90_000 - (Double(t.videoTime) + wanted)
            // more than a second behind, the next piece is put right at once (see `picture`); too far ahead can only
            // be taken back a little at a time, because time in a file never runs backwards
            if apart < 90_000 { wanted += max(-natural / 10, min(natural / 10, apart / 8)) }
            if natural > 0, abs(wanted - natural) >= 1 {
                var given = 0.0
                for i in t.group.indices {
                    let d = Double(t.group[i].duration)
                    let to = i == t.group.count - 1 ? wanted - given : (d * wanted / natural).rounded()
                    t.group[i].duration = UInt32(max(1, min(to, Double(Vault.longestPicture)))); given += to
                }
            }
        }
        var soundTime = t.soundTime
        var samples: UInt64 = 0
        if let s = t.sound, !t.packets.isEmpty {
            // sound is placed beside its pictures, never before where the last sound ended
            let at = UInt64(Double(t.videoTime) / 90_000 * Double(max(s.rate, 1)))
            soundTime = max(soundTime, at)
            samples = s.kind == .aac ? UInt64(t.packets.count) * 1024 : UInt64(t.packets.reduce(0) { $0 + $1.count } / max(min(s.channels, 8), 1))
        }
        let piece = FMP4.recordingFragment(sequence: t.seq, videoTime: t.videoTime, pictures: t.group, sound: t.sound, soundTime: soundTime, packets: t.packets)
        let span = t.group.reduce(UInt64(0)) { $0 + UInt64($1.duration) }
        t.group = []; t.packets = []; t.groupBytes = 0
        do {
            try fault?(t.name, "write")
            try fh.write(contentsOf: piece)
        } catch {
            // Whatever part of the piece got there is a torn tail, which players skip; the file is closed and a
            // later complete picture starts a new one. A file that never got a whole piece is not left lying about.
            let empty = t.seq == 1, u = t.url
            shut(t, failing: true); failed(t, "write", error)
            t.retryAt = clock() + 10
            if empty, let u {
                try? FileManager.default.removeItem(at: u)
                t.lock.lock(); t.files.removeAll { $0.url == u }; t.lock.unlock()
            }
            return
        }
        t.seq &+= 1
        t.videoTime += span
        t.writtenTo = t.videoTime
        t.soundTime = soundTime + samples
        t.size += Int64(piece.count)
        let now = clock()
        t.lock.lock()
        t.lastWrite = now
        if let i = t.files.indices.last, t.files[i].url == t.url { t.files[i] = File(camera: t.name, start: t.files[i].start, url: t.files[i].url, bytes: t.size) }
        t.lock.unlock()
        if abs(now - t.synced) >= 5 {
            t.synced = now
            do { try fh.synchronize() } catch { shut(t, failing: true); failed(t, "write", error); t.retryAt = now + 10 }
        }
    }

    /// Starts a new file. Writing queue only.
    private func open(_ t: Track, _ v: VideoTrack, _ now: Double) {
        sl.lock(); let r = root; sl.unlock()
        let fm = FileManager.default
        let (day, time) = Vault.stamp(now)
        let dayDir = t.dir.appendingPathComponent(day, isDirectory: true)
        var u = dayDir.appendingPathComponent("\(t.name)-\(time).mp4")
        do {
            try fault?(t.name, "open")
            // a camera's folder is only ever made inside a recording folder that is really there
            guard fm.fileExists(atPath: r.appendingPathComponent(Vault.markerName).path) else { throw Vault.problem("the recording disk is not connected") }
            try fm.createDirectory(at: dayDir, withIntermediateDirectories: true)
            // two files of one camera in one second (a restart, a change of settings): the later one says so
            var n = 2
            while fm.fileExists(atPath: u.path), n < 100 { u = dayDir.appendingPathComponent("\(t.name) \(n)-\(time).mp4"); n += 1 }
            guard fm.createFile(atPath: u.path, contents: nil) else { throw Vault.problem("the file could not be made") }
            let fh = try FileHandle(forWritingTo: u)
            let head = FMP4.recordingHeader(v, sound: t.wantSound)
            do { try fh.write(contentsOf: head) } catch { try? fh.close(); try? fm.removeItem(at: u); throw error }
            t.fh = fh; t.url = u
            t.video = v; t.sound = t.wantSound
            t.fileStart = now; t.size = Int64(head.count)
            t.seq = 1; t.videoTime = 0; t.writtenTo = 0; t.soundTime = 0; t.lastRTP = nil; t.synced = now
            t.lock.lock(); t.files.append(File(camera: t.name, start: now, url: u, bytes: t.size)); t.openURL = u; t.lock.unlock()
        } catch { t.fh = nil; t.url = nil; t.retryAt = now + 10; failed(t, "open", error) }
    }

    /// Closes the open file, forcing what was written onto the disk first. The piece in hand is not written:
    /// callers that want it kept flush first. Writing queue only.
    private func shut(_ t: Track, failing: Bool = false) {
        t.group = []; t.packets = []; t.groupBytes = 0; t.mid = false
        guard let fh = t.fh else { return }
        t.recoveryUntil = nil
        t.awaitingKey = false
        if !failing, t.videoTime > 0, t.videoTime < 90_000 {
            t.lock.lock(); t.shortFiles += 1; t.lock.unlock()
        }
        let u = t.url, end = t.fileStart + Double(t.writtenTo) / 90_000
        t.fh = nil; t.url = nil; t.video = nil
        t.lock.lock(); t.openURL = nil; t.lock.unlock()
        // after a failure that has already been counted the file is only let go of: the disk is not asked again
        if failing { try? fh.close(); return }
        // a network disk often only owns up to a failed write here
        do {
            try fh.synchronize(); try fh.close()
            if let u { remember(u, ends: end) }                     // known, so the file need not be read for it
        } catch { try? fh.close(); failed(t, "close", error); t.retryAt = clock() + 10 }
    }

    // MARK: reading

    /// Every file of a camera, oldest first.
    public func files(_ id: String) -> [File] {
        // a camera that has sent nothing since the folder was opened still has what was found there
        tl.lock(); let t = tracks[id], found = names[id].flatMap { pending[$0] }; tl.unlock()
        guard let t else { return found ?? [] }
        t.lock.lock(); defer { t.lock.unlock() }
        return t.files
    }

    /// The file a camera is being written to now, and when the last picture went into it.
    func writing(_ id: String) -> (open: URL?, last: Double) {
        tl.lock(); let t = tracks[id]; tl.unlock()
        guard let t else { return (nil, 0) }
        t.lock.lock(); defer { t.lock.unlock() }
        return (t.openURL, t.lastWrite)
    }

    /// Where a closed file's last picture ends: worked out once, since a closed file does not change.
    func measured(_ f: File) -> Double {
        el.lock(); let known = ends[f.url]; el.unlock()
        if let known { return known }
        if let end = VaultCursor.tailEnd(of: f) { remember(f.url, ends: end); return end }
        // a file without a picture ends where it began. One that could not be read to its end (the share is away) is
        // asked again next time: what was found of it is not remembered
        let end = VaultCursor.walkedEnd(of: f) ?? f.start
        if VaultCursor.readable(f) { remember(f.url, ends: end) }
        return end
    }

    /// Whether what follows a file tells where it ends: it ran its full length and the next one began at once.
    static func runsOn(_ f: File, into next: File) -> Bool {
        next.start - f.start >= Vault.fileLength && next.start - f.start <= Vault.fileLength + 30
    }

    /// Works out, in the background, where the files found on the disk end (the newest first), so that whoever first
    /// asks for the list after a start does not wait for it.
    private func warm(_ lists: [[File]]) {
        var odd = [File]()
        for l in lists { for (i, f) in l.enumerated() where i + 1 == l.count || !Vault.runsOn(f, into: l[i + 1]) { odd.append(f) } }
        odd.sort { $0.start > $1.start }
        warming.async { [weak self] in
            for f in odd {
                guard let self, self.available else { return }
                _ = self.measured(f)
                usleep(20_000)                                      // the recordings being written go first
            }
        }
    }
    private let warming = DispatchQueue(label: "vault.warm", qos: .utility)

    private func remember(_ u: URL, ends end: Double?) {
        el.lock(); defer { el.unlock() }
        if end != nil, ends.count > 100_000 { ends.removeAll() }
        ends[u] = end
    }

    /// What is remembered of a file's end, without looking at the file.
    func rememberedEnd(_ u: URL) -> Double? { el.lock(); defer { el.unlock() }; return ends[u] }

    public func health() -> [Health] {
        tl.lock(); let all = tracks; tl.unlock()
        return all.map { id, t in
            t.pl.lock(); let d = t.dropped, pauses = t.pauses, longest = t.longestPause; t.pl.unlock()
            t.lock.lock(); defer { t.lock.unlock() }
            return Health(camera: id, pauses: pauses, longestPause: longest, sourceJumps: t.sourceJumps, hevcBreaks: t.hevcBreaks, shortFiles: t.shortFiles, dropped: d, errors: t.errors, lastError: t.lastError, lastErrorAt: t.lastErrorAt, lastWrite: t.lastWrite,
                          files: t.files.count, bytes: t.files.reduce(0) { $0 + $1.bytes }, oldest: t.files.first?.start ?? 0)
        }.sorted { $0.camera < $1.camera }
    }

    public var bytesOnDisk: Int64 {
        tl.lock(); let all = Array(tracks.values) + Array(orphans.values); tl.unlock()
        var sum: Int64 = 0
        for t in all { t.lock.lock(); sum += t.files.reduce(0) { $0 + $1.bytes }; t.lock.unlock() }
        return sum
    }

    // MARK: space

    private static func space(_ u: URL) -> (free: Int64, total: Int64) {
        let fs = try? FileManager.default.attributesOfFileSystem(forPath: u.path)
        return ((fs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0, (fs?[.systemSize] as? NSNumber)?.int64Value ?? 0)
    }

    /// Deletes one file (never the open one), and its day folder when that was the last in it.
    private func remove(_ t: Track, _ f: File) -> Bool {
        let fm = FileManager.default
        do { try fault?(t.name, "delete"); try fm.removeItem(at: f.url) }
        catch { if fm.fileExists(atPath: f.url.path) { return false } }
        t.lock.lock(); t.files.removeAll { $0.url == f.url }; t.lock.unlock()
        remember(f.url, ends: nil)
        rmdir(f.url.deletingLastPathComponent().path)                      // only ever an empty folder
        return true
    }

    private func housekeeping() {
        look()
        guard available else { return }
        sl.lock(); let r = root; sl.unlock()
        let now = clock()
        tl.lock()
        // a camera that is being recorded but has sent nothing since the folder was opened still has its old video aged out
        for (id, n) in names where tracks[id] == nil && pending[n] != nil {
            let t = Track(n, r.appendingPathComponent(n, isDirectory: true)); t.files = pending.removeValue(forKey: n) ?? []
            tracks[id] = t
            let v = latest[id], a = latestSound[id]
            t.q.async { t.want = v; t.wantSound = a }             // as in `track`: it is told what its camera last announced
        }
        let live = tracks, gone = orphans, rules = keeps, standard = self.standard
        tl.unlock()
        var stuck = Set<URL>()
        var slow = false
        // the open file is known exactly, however long the disk has kept it waiting; the newest file of a camera that
        // wrote lately is left alone as well
        func current(_ t: Track) -> URL? { t.lock.lock(); defer { t.lock.unlock() }; return t.openURL ?? (now - t.lastWrite < Vault.fileLength * 2 ? t.files.last?.url : nil) }
        func clear(_ t: Track, _ keep: Keep) {
            t.pl.lock(); if t.skipping { slow = true }; t.pl.unlock()
            let current = current(t)
            t.lock.lock(); var list = t.files.filter { $0.url != current }; t.lock.unlock()
            if keep.days > 0 {
                // a file goes when all of it is older than asked for
                for f in list where f.start + Vault.fileLength < now - keep.days * 86_400 { if !remove(t, f) { stuck.insert(f.url) } }
                list.removeAll { $0.start + Vault.fileLength < now - keep.days * 86_400 }
            }
            if keep.bytes > 0 {
                t.lock.lock(); let all = t.files.reduce(Int64(0)) { $0 + $1.bytes }; t.lock.unlock()      // what is there now, after the clearing by age
                t.lock.lock(); let held = t.files.filter { stuck.contains($0.url) }.reduce(Int64(0)) { $0 + $1.bytes }; t.lock.unlock()
                var over = all - held - keep.bytes                         // what cannot be deleted is not made up for with newer video
                for f in list where over > 0 && !stuck.contains(f.url) {
                    if remove(t, f) { over -= f.bytes } else { stuck.insert(f.url) }
                }
            }
        }
        for (id, t) in live { clear(t, rules[id] ?? standard) }
        for t in gone.values {
            clear(t, standard)
            t.lock.lock(); let none = t.files.isEmpty; t.lock.unlock()
            if none { rmdir(t.dir.path); tl.lock(); if orphans[t.name] === t { orphans[t.name] = nil }; tl.unlock() }
        }
        // the disk itself running low: the oldest file of all goes first, whichever camera it is
        var (free, size) = Vault.space(r)
        sl.lock(); measured = (free, size); sl.unlock()
        let floor = Recording.reserve(total: size)
        var early = 0
        let everyone = Array(live.values) + Array(gone.values)
        while free < floor, early < 500 {
            var oldest: (Track, File)?
            for t in everyone {
                let current = current(t)
                t.lock.lock()
                if let f = t.files.first(where: { $0.url != current && !stuck.contains($0.url) }), f.start < (oldest?.1.start ?? .infinity) { oldest = (t, f) }
                t.lock.unlock()
            }
            guard let o = oldest else { break }
            guard remove(o.0, o.1) else { stuck.insert(o.1.url); continue }
            free = max(free + o.1.bytes, Vault.space(r).free)
            early += 1
        }
        sl.lock()
        if slow { troubleAt = now; if trouble.isEmpty { trouble = "the disk is too slow or not answering" } }
        let why = trouble, recent = now - troubleAt < 90 && now >= troubleAt
        sl.unlock()
        let n: String
        if recent { n = "Camdwell could not save part of the full-quality recording (\(why)). Check the recording disk in Settings." }
        else if !stuck.isEmpty { n = "Camdwell could not clear out old full-quality video, so the disk may fill up. Check that the disk can be written to." }
        else if early > 0 || free < floor { n = "The full-quality recording disk is nearly full, so Camdwell is keeping less than you asked for. Choose a larger disk, fewer days or fewer cameras in Settings." }
        else { n = "" }
        setNotice(n)
        // a camera that has stopped sending has its file closed, so that the file is whole and can age out
        for t in live.values {
            t.q.async {
                t.pl.lock(); let quiet = self.clock() - t.lastSeen > 60; t.pl.unlock()
                if quiet, t.fh != nil { self.flush(t, nextRTP: nil); self.shut(t) }
            }
        }
    }

    /// Writes what each camera has in hand and closes its file; for when recording is switched off, moved, or the
    /// program is stopping. Waits a few seconds at most.
    public func stop() {
        // nothing new is taken in from here on (`available` says no); what was already handed over is still written,
        // ahead of the closing below, which waits its turn in each camera's queue
        sl.lock(); stopped = true; sl.unlock()
        tl.lock(); let all = Array(tracks.values) + Array(orphans.values); tl.unlock()
        let done = DispatchGroup()
        for t in all { done.enter(); t.q.async { self.flush(t, nextRTP: nil); self.shut(t); done.leave() } }
        _ = done.wait(timeout: .now() + 5)
    }

    // MARK: for tests

    func housekeepNow() { work.sync { housekeeping() } }
    func drain() {
        work.sync {}
        tl.lock(); let all = Array(tracks.values) + Array(orphans.values); tl.unlock()
        for t in all { t.q.sync {} }
        tell.sync {}
    }
    /// Writes the piece in hand of every camera and closes its file, as stopping the program would.
    func close() {
        tl.lock(); let all = Array(tracks.values); tl.unlock()
        for t in all { t.q.sync { self.flush(t, nextRTP: nil); self.shut(t) } }
    }
}
