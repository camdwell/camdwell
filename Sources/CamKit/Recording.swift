import Foundation

/// The rolling recording of every camera, kept for a chosen number of days in a folder the user picks: this Mac,
/// an external drive, or a network share. Video is stored exactly as the camera sent it (no re-encoding), in
/// ten-minute pieces, each with a small index beside it, so days of video cost no memory: an index is read only
/// when someone looks at that stretch of time.
///
/// Rules borrowed from long-running recorders (Frigate, Scrypted NVR): the oldest video goes first; when the
/// disk runs low the recording shrinks rather than stops; and a missing disk pauses recording visibly instead of
/// quietly filling the Mac's own disk.
public final class Recording {

    /// One recorded frame: where it is on disk and when it was received.
    public struct Frame {
        public let t: Double
        public let chunk: Int32
        public let i: Int32            // position within the chunk
        public let off: UInt32
        public let size: UInt32
        public let key: Bool
        public let pv: Int16           // which parameter set decodes it
    }

    /// How the recording of one camera is going, for the settings page and for alerts.
    public struct Health {
        public let camera: String
        /// Frames not kept because the disk could not take them fast enough.
        public let pauses: Int
        public let longestPause: Double
        public let dropped: Int
        /// Times the disk refused a write since launch.
        public let errors: Int
        public let lastError: String
        public let lastErrorAt: Double
        /// When a frame of this camera last reached the disk (0 if none has since launch).
        public let lastWrite: Double
    }

    /// Use input time normally. During a short burst of late packets, advance
    /// by the sender's clock until delivery catches up. Never fill a source
    /// discontinuity, and bound recovery if the sender clock is unreliable.
    /// Some cameras number their pictures as if they sent 25 a second whatever
    /// they really send. Late packets catch up; such a clock falls further and
    /// further behind, and is then not used again for a minute.
    private struct MediaClock {
        var previous: UInt32?
        var rate = 0
        var time = 0.0
        var deadline: Double?
        private var least = 0.0, last = 0.0, slipped = 0, distrustUntil = -Double.infinity

        mutating func stamp(_ rtp: UInt32?, rate: Int, arrival: Double) -> Double {
            defer { previous = rtp; self.rate = rate }
            if let before = previous, let rtp, rate > 0, rate == self.rate {
                let step = Double(rtp &- before) / Double(rate)
                let expected = time + step
                let late = arrival - expected
                if step > 0 && step <= 0.5 && late > 0.005 && late <= 10 {
                    if late > 0.25 && deadline == nil && !(arrival < distrustUntil && arrival > distrustUntil - 60) {
                        deadline = arrival + 10
                        least = late; last = late; slipped = 0
                    }
                    slipped = late > least + 0.1 && late >= last ? slipped + 1 : 0
                    least = min(least, late); last = late
                    if deadline != nil && slipped >= 2 { deadline = nil; distrustUntil = arrival + 60 }
                    if let deadline, arrival < deadline {
                        time = expected
                        return time
                    }
                }
            }
            deadline = nil
            time = arrival
            return arrival
        }
    }

    /// One camera's recording. Three kinds of state, each with its own rule:
    /// - what readers need (`params`, `chunks`, `current`, ...) is guarded by `lock`;
    /// - the open files belong to `q` alone: nothing else touches them, so a disk that hangs can only ever hold up `q`;
    /// - how much is waiting for the disk is guarded by `pl`, which is never held while anything else is taken.
    private final class Track {
        let id: String
        let dir: URL
        let q: DispatchQueue
        let lock = NSLock()
        var params = [(RTSPClient.Codec, [Data])]()
        var chunks = [Int32]()                    // every chunk on disk, ascending
        var chunk: Int32 = -1                     // the one being written
        var opening: Int32 = -1                   // the one the writer has set about opening: never cleared out from under it
        var using = -1                            // which of `params` the camera is sending now
        var want: (RTSPClient.Codec, [Data])?     // the writing queue's own: the settings that go with the frames now reaching it
        var lastSeen = 0.0                        // when the camera last sent anything at all (guarded by `pl`)
        var current = [Frame]()
        var cache = [(Int32, [Frame])]()          // a few recently read chunks, newest first
        var covered = [Int32: [(Double, Double)]]()   // the stretches found in pieces that are finished, by piece
        var written: Int64 = 0                    // bytes since launch, for the space estimate
        var since = 0.0
        var dead = false                          // the folder was changed: whatever is still queued is let go
        var errors = 0
        var lastError = ""
        var lastErrorAt = 0.0
        var lastWrite = 0.0
        // the writing queue's own
        var fh: FileHandle?
        var ix: FileHandle?
        var ah: FileHandle?                       // the sound recorded beside this chunk, if the camera sends any
        var off: UInt32 = 0
        var open: Int32 = -1
        var lastT = 0.0
        var synced = 0.0
        var soundEnd: UInt64 = 0                  // where the last whole packet of sound ends in the open piece
        var said = 0.0
        // what is waiting for the disk
        let pl = NSLock()
        var pending = 0
        var skipping = false
        var pauses = 0
        var longestPause = 0.0
        var previousArrival: Double?
        // Independent RTP origins and rates, both owned by the serial writer.
        var videoClock = MediaClock()
        var audioClock = MediaClock()
        var dropped = 0

        let home: URL                             // the recording folder this track belongs to

        init(_ id: String, _ dir: URL) {
            self.id = id; self.dir = dir
            home = dir.deletingLastPathComponent()
            q = DispatchQueue(label: "recorder.write." + id, qos: .utility)
        }

        var isDead: Bool { lock.lock(); defer { lock.unlock() }; return dead }
        func bin(_ c: Int32) -> URL { dir.appendingPathComponent("\(c).bin") }
        func idx(_ c: Int32) -> URL { dir.appendingPathComponent("\(c).idx") }
        func aud(_ c: Int32) -> URL { dir.appendingPathComponent("\(c).aud") }
        var par: URL { dir.appendingPathComponent("params.par") }
    }

    /// What the settings window shows about the place being recorded to.
    public struct Place {
        public var path: String
        public var volume: String
        public var available: Bool
        public var freeBytes: Int64
        public var totalBytes: Int64
        public var network: Bool
    }

    public static let chunkLen = 600.0
    private static let recLen = 19            // time 8, offset 4, size 4, key 1, parameter set 2
    /// A piece is closed before its offsets could outgrow the four bytes they are stored in.
    private static let chunkMax: UInt32 = 3_500_000_000

    // Locks, and the one order they may be taken in: `tl`, then `sl`. A track's `lock`, a track's `pl` and `cl`
    // are each taken alone, never with another lock held and never around a call that takes one.
    private let sl = NSLock()                 // where the recording goes, and what the user is told about it
    private var root: URL
    private var wanted: URL                   // the folder asked for (a second copy of the program records elsewhere, but this is what is shown)
    private var expectMarker: Bool            // this folder has been recorded to before: its marker file must be there, or the disk is not connected
    private var scratch = false               // a second copy of the app (tests) records into a throw-away folder
    private var lockFD: Int32 = -1
    private var isAvailable = true
    private var theNotice = ""
    private var trouble = ""                  // the latest failure to save, and when
    private var troubleAt = 0.0
    private let tl = NSLock()
    private var tracks = [String: Track]()
    private var latest = [String: (RTSPClient.Codec, [Data])]()      // what each camera is sending now, whatever folder is open
    private let cl = NSLock()
    private var total: Int64 = 0
    private let work = DispatchQueue(label: "recorder.housekeeping", qos: .utility)
    /// `onState` is called here, never on a camera's own queue: what the listener does (it may well look at the disk)
    /// must not be able to hold a camera up.
    private let tell = DispatchQueue(label: "recorder.state", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let clock: () -> Double

    /// How long `wipe` waits for the disk before giving up (seconds).
    var wipeWait = 15.0
    private final class Called: @unchecked Sendable {
        private let l = NSLock(); private var on = false
        var isSet: Bool { l.lock(); defer { l.unlock() }; return on }
        func set() { l.lock(); on = true; l.unlock() }
    }

    /// How much video of one camera may wait for a slow disk before frames are let go instead (bytes).
    /// More than `RecordingGate` holds back, which arrives all at once when an event begins.
    public var buffer = 48_000_000
    /// For tests: called on the writing queue before each file operation ("open", "write", "index", "sound",
    /// "delete") of a camera. Throwing makes that operation fail; sleeping makes the disk slow.
    var fault: ((String, String) throws -> Void)?

    /// False while the chosen disk is not connected: nothing is recorded then.
    public var available: Bool { sl.lock(); defer { sl.unlock() }; return isAvailable }
    /// A sentence for the user when something about the recording needs their attention; empty otherwise.
    public var notice: String { sl.lock(); defer { sl.unlock() }; return theNotice }
    /// Told whenever `available` or `notice` changes, on a queue of the recorder's own.
    public var onState: ((Bool, String) -> Void)? {
        get { ol.lock(); defer { ol.unlock() }; return listener }
        set { ol.lock(); listener = newValue; ol.unlock() }
    }
    private let ol = NSLock()                 // taken alone, like `cl`
    private var listener: ((Bool, String) -> Void)?
    /// How many days to keep, asked for whenever old video is cleared out.
    public var days: () -> Double

    public var bytesOnDisk: Int64 { cl.lock(); defer { cl.unlock() }; return total }
    private func count(_ n: Int64) { cl.lock(); total = max(0, total + n); cl.unlock() }

    /// `usedBefore` says this folder has held the recording before (see `markerFound`): a folder on a disk that is not
    /// connected must not be quietly re-created on the machine's own disk. `clock` and `housekeeping` are for tests.
    public init(folder: URL, usedBefore: Bool, days: @escaping () -> Double,
                clock: @escaping () -> Double = { Date().timeIntervalSince1970 }, housekeeping: Bool = true) {
        root = folder
        wanted = folder
        expectMarker = usedBefore
        self.days = days
        self.clock = clock
        openRoot()
        guard housekeeping else { return }
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now() + 20, repeating: 30)
        t.setEventHandler { [weak self] in self?.housekeeping() }
        t.resume()
        timer = t
    }

    deinit {
        timer?.cancel()
        sl.lock(); let fd = lockFD; lockFD = -1; sl.unlock()
        if fd >= 0 { close(fd) }
    }

    // MARK: where

    private func marker(_ u: URL) -> URL { u.appendingPathComponent(".camdwell-recordings") }
    private var asked: URL { sl.lock(); defer { sl.unlock() }; return wanted }
    private var folder: URL { sl.lock(); defer { sl.unlock() }; return root }
    /// True once the folder holds its marker file: the caller should remember that, and say so next time (`usedBefore`).
    public var markerFound: Bool { FileManager.default.fileExists(atPath: marker(asked).path) }

    /// Whether the folder can be used right now. A folder on a drive that is not plugged in (or a share that is not
    /// connected) must not be created on the machine's own disk under the same path: on macOS such folders live under
    /// /Volumes/<disk>, and everywhere a folder that was used before must still hold its marker file.
    private func reachable(_ u: URL) -> Bool {
        sl.lock(); let want = wanted, expect = expectMarker; sl.unlock()
        let fm = FileManager.default
        let parts = u.standardizedFileURL.pathComponents
        if parts.count > 2, parts[1] == "Volumes" {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: "/Volumes/" + parts[2], isDirectory: &isDir), isDir.boolValue else { return false }
        }
        if expect, u == want, !fm.fileExists(atPath: marker(u).path) { return false }
        guard (try? fm.createDirectory(at: u, withIntermediateDirectories: true)) != nil, fm.isWritableFile(atPath: u.path) else { return false }
        if u == want {
            if !fm.fileExists(atPath: marker(u).path) { fm.createFile(atPath: marker(u).path, contents: Data("Camdwell keeps its recording in this folder.\n".utf8)) }
            // From here on the marker must be there: if the disk under this path goes away, the empty folder left
            // behind on the machine's own disk is not taken for it.
            if fm.fileExists(atPath: marker(u).path) { sl.lock(); if wanted == u { expectMarker = true }; sl.unlock() }
        }
        return true
    }

    /// Stops a track being written to: what is already queued for it is let go, and its files are closed in turn.
    private func retire(_ t: Track) {
        t.lock.lock(); t.dead = true; t.lock.unlock()
        t.q.async { Recording.finish(t) }                // not through `self`: a recorder that is finished with must not be kept alive by this
    }

    /// Opens the folder afresh. Only ever runs on the housekeeping queue (or before anything else exists).
    private func openRoot() {
        // nothing is taken in while the folder is being opened: a frame arriving now must not start a track that
        // the scan is about to replace
        sl.lock(); isAvailable = false; sl.unlock()
        tl.lock(); let old = tracks; tracks = [:]; tl.unlock()
        for t in old.values { retire(t) }
        cl.lock(); total = 0; cl.unlock()
        sl.lock(); let was = lockFD; lockFD = -1; var r = root; let wasSpare = scratch; scratch = false; sl.unlock()
        if was >= 0 { close(was) }
        var ok = reachable(r)
        var spare = false
        if ok {
            let fd = open(r.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)      // never handed on to a program this one starts: it would hold the lock
            // Asked a few times over a second: a program this one has just started holds a copy of the lock for an
            // instant, and a copy of this one that is closing down holds it a little longer.
            var locked = false, why: Int32 = 0
            for n in 0..<10 where fd >= 0 && !locked {
                if n > 0 { usleep(100_000) }
                locked = flock(fd, LOCK_EX | LOCK_NB) == 0
                why = errno
                if !locked, why != EWOULDBLOCK, why != EINTR { break }
            }
            // Only "someone else holds it" means another copy is recording here. A share that has no locks to give
            // (some network disks) is recorded to all the same, rather than quietly somewhere else.
            if fd >= 0, locked || (why != EWOULDBLOCK && why != EINTR) {
                if !locked { print("rec: \(r.path) cannot be locked (\(String(cString: strerror(why)))); recording to it without a lock"); fflush(stdout) }
                sl.lock(); lockFD = fd; scratch = false; sl.unlock()
                scan(r)
            } else if fd < 0 {
                ok = false                                  // it cannot be written to after all
            } else {
                close(fd)
                spare = true
                r = FileManager.default.temporaryDirectory.appendingPathComponent("camdwell-rec-\(getpid())", isDirectory: true)
                // (left as it is if this copy was already recording there: what it holds is not thrown away)
                if !wasSpare { try? FileManager.default.removeItem(at: r) }
                try? FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: marker(r).path, contents: nil)
                sl.lock(); scratch = true; root = r; sl.unlock()
                if wasSpare { scan(r) }
            }
        }
        setState(available: ok || spare, notice: ok || spare ? "" : "The disk chosen for recordings is not connected, so nothing is being recorded. Connect it, or choose another place in Settings.")
        // Cameras only announce their video settings when they connect or change them. A folder that has just been
        // opened (a new place, or a disk that came back) must be told what each camera is sending, or nothing of
        // theirs could be recorded until they next reconnected.
        tl.lock(); let known = latest; tl.unlock()
        for (id, p) in known { params(id, p.0, p.1) }
        notePlace()
    }

    private func setState(available a: Bool, notice n: String) {
        sl.lock()
        let changed = a != isAvailable || n != theNotice
        isAvailable = a; theNotice = n
        sl.unlock()
        if changed { tell.async { [weak self] in self?.onState?(a, n) } }
    }

    /// Changes what the user is told, but only while recording is on: it never switches recording back on by itself.
    private func setNotice(_ n: String) {
        sl.lock()
        let changed = isAvailable && n != theNotice
        if changed { theNotice = n }
        sl.unlock()
        if changed { tell.async { [weak self] in self?.onState?(true, n) } }
    }

    /// Finds what is already recorded: only file names and sizes are read here, never the video or its indexes.
    /// A folder whose camera has since been removed is found too, so that its video ages out like any other.
    private func scan(_ r: URL) {
        let fm = FileManager.default
        var sum: Int64 = 0
        var found = [String: Track]()
        for dir in (try? fm.contentsOfDirectory(at: r, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let t = Track(dir.lastPathComponent, dir)
            if let d = try? Data(contentsOf: t.par) { t.params = Recording.decodeParams(d) }      // which of them the camera is sending now is not known until it says
            var cs = Set<Int32>()
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? [] where ["bin", "idx", "aud"].contains(f.pathExtension) {
                guard let c = Int32(f.deletingPathExtension().lastPathComponent) else { continue }
                if f.pathExtension == "bin" { cs.insert(c) }
                sum += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
            t.chunks = cs.sorted()
            if !t.chunks.isEmpty || !t.params.isEmpty { found[t.id] = t }
        }
        // a camera that sent a frame while the folder was being read starts again on the track found for it
        tl.lock(); let early = tracks; tracks = found; tl.unlock()
        for t in early.values { retire(t) }
        cl.lock(); total = sum; cl.unlock()
        print(String(format: "rec: %.2f GB already recorded in %@ (%d cameras)", Double(sum) / 1e9, r.path, found.count)); fflush(stdout)
    }

    /// Moves recording to another folder. What was recorded in the old folder stays there, untouched.
    public func use(folder: URL) {
        work.async {
            self.sl.lock()
            self.root = folder
            self.wanted = folder
            self.expectMarker = false               // the user has just pointed at it: it may be made
            self.sl.unlock()
            self.openRoot()
        }
    }

    /// Free and total space of the disk that holds `u`, measured now.
    ///
    /// Two traps, both of which once let a Mac's disk fill to the last gigabyte while the guard against it slept:
    /// - Foundation keeps a URL's resource values once they have been read. Asked through the recording folder's URL,
    ///   which lives as long as the program, the free space never changed from the day it was first asked. So the
    ///   disk is asked through a URL made afresh each time, with nothing kept.
    /// - On macOS the figure for "important" use counts space the system could purge (old snapshots, caches), which
    ///   it may not free in time. The smaller of that and the space really free now is believed.
    static func space(_ u: URL) -> (free: Int64, total: Int64) {
        let fm = FileManager.default
        var path = u.path
        while !fm.fileExists(atPath: path), path.count > 1 { path = (path as NSString).deletingLastPathComponent }
        let fs = try? fm.attributesOfFileSystem(forPath: path)
        var free = (fs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        #if canImport(Darwin)
        var probe = URL(fileURLWithPath: path)
        probe.removeAllCachedResourceValues()
        if let f = (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage, f > 0 {
            free = free > 0 ? min(free, f) : f
        }
        #endif
        return (free, (fs?[.systemSize] as? NSNumber)?.int64Value ?? 0)
    }

    /// What is shown about the recording place. Looking at a disk can take as long as the disk likes (a network share
    /// that has stopped answering), so that is only ever done on the housekeeping queue; whoever asks is given the
    /// latest answer at once.
    public var place: Place {
        sl.lock(); let kept = placeKept, a = isAvailable; sl.unlock()
        guard var p = kept else { return lookAtPlace() }
        p.available = a
        return p
    }
    private var placeKept: Place?
    private func notePlace() { let p = lookAtPlace(); sl.lock(); placeKept = p; sl.unlock() }

    private func lookAtPlace() -> Place {
        let shown = asked
        let (free, size) = Recording.space(shown)
        var name = "This machine", network = false
        #if canImport(Darwin)
        var probe = shown
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe = probe.deletingLastPathComponent() }
        let v = try? probe.resourceValues(forKeys: [.volumeNameKey, .volumeIsLocalKey])
        if let n = v?.volumeName { name = n }
        network = v?.volumeIsLocal == false
        #else
        // the longest mount point that holds the folder, and whether it is a network file system
        var best = ""
        let mounts = String(decoding: FileHandle(forReadingAtPath: "/proc/mounts")?.readDataToEndOfFile() ?? Data(), as: UTF8.self)
        for line in mounts.split(separator: "\n") {
            let f = line.split(separator: " ")
            guard f.count > 2 else { continue }
            let mp = String(f[1])
            if (shown.path == mp || shown.path.hasPrefix(mp == "/" ? "/" : mp + "/")), mp.count > best.count {
                best = mp
                network = ["nfs", "nfs4", "cifs", "smb3", "smbfs", "fuse.sshfs"].contains(String(f[2]))
            }
        }
        if best.count > 1 { name = best }
        #endif
        return Place(path: shown.path, volume: name, available: available, freeBytes: free, totalBytes: size, network: network)
    }

    // MARK: writing

    public func url(_ id: String, _ chunk: Int32) -> URL { known(id)?.bin(chunk) ?? folder.appendingPathComponent(id, isDirectory: true).appendingPathComponent("\(chunk).bin") }

    private func track(_ id: String) -> Track {
        tl.lock(); defer { tl.unlock() }
        if let t = tracks[id] { return t }
        sl.lock(); let r = root; sl.unlock()
        let t = Track(id, r.appendingPathComponent(id, isDirectory: true)); tracks[id] = t
        // A camera that was forgotten (silent for a long while) and has started sending again does not announce its
        // settings afresh: what it last announced goes ahead of its frames.
        if let l = latest[id] { t.q.async { self.keep(t, l.0, l.1) } }
        return t
    }

    private func known(_ id: String) -> Track? { tl.lock(); defer { tl.unlock() }; return tracks[id] }

    private static func encodeParams(_ codec: RTSPClient.Codec, _ sets: [Data]) -> Data {
        var d = Data([codec == .h265 ? 1 : 0, UInt8(min(sets.count, 255))])
        for s in sets.prefix(255) { var n = UInt32(s.count); withUnsafeBytes(of: &n) { d.append(contentsOf: $0) }; d.append(s) }
        return d
    }

    private static func decodeParams(_ d: Data) -> [(RTSPClient.Codec, [Data])] {
        var out = [(RTSPClient.Codec, [Data])]()
        let b = [UInt8](d)
        var i = 0
        while i + 2 <= b.count {
            let codec: RTSPClient.Codec = b[i] == 1 ? .h265 : .h264
            let n = Int(b[i + 1]); i += 2
            var sets = [Data]()
            for _ in 0..<n {
                guard i + 4 <= b.count else { return out }
                let len = Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
                i += 4
                guard len >= 0, i + len <= b.count else { return out }
                sets.append(Data(b[i..<(i + len)])); i += len
            }
            out.append((codec, sets))
        }
        return out
    }

    /// A failure to save: counted, logged (at most twice a minute per camera) and put in front of the user.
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
        if say { print("rec: could not save \(t.id) (\(what)): \(why)"); fflush(stdout) }
        sl.lock(); trouble = why; troubleAt = now; sl.unlock()
        setNotice(Recording.sorry(why))
    }

    private static func problem(_ why: String) -> NSError { NSError(domain: "Camdwell", code: 1, userInfo: [NSLocalizedDescriptionKey: why]) }

    private static func sorry(_ why: String) -> String {
        "Camdwell could not save part of the recording (\(why)). Check the recording disk in Settings."
    }

    /// Closes a track's files, having first made sure what was written is really on the disk. Writing queue only.
    private func shut(_ t: Track) { Recording.finish(t) }

    private static func finish(_ t: Track) {
        try? t.fh?.synchronize(); try? t.ix?.synchronize(); try? t.ah?.synchronize()
        try? t.fh?.close(); try? t.ix?.close(); try? t.ah?.close()
        t.fh = nil; t.ix = nil; t.ah = nil
    }

    /// A camera's folder is only ever made inside a recording folder that is really there (its marker file says so):
    /// when a disk is unplugged, its path must not be quietly made again on the machine's own disk.
    private func makeFolder(_ t: Track) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: marker(t.home).path) else { throw Recording.problem("the recording disk is not connected") }
        if !fm.fileExists(atPath: t.dir.path) { try fm.createDirectory(at: t.dir, withIntermediateDirectories: false) }
    }

    /// Hands work to a camera's writing queue, unless too much is already waiting for the disk. Then frames are let
    /// go (and counted) until the queue has drained and the camera sends a complete picture to start again from:
    /// a slow or hung disk must cost recorded video, never the camera's connection or the machine's memory.
    private func queue(_ t: Track, bytes: Int, key: Bool, sound: Bool = false, _ job: @escaping () -> Void) {
        t.pl.lock()
        if t.skipping, key, t.pending <= buffer / 2 { t.skipping = false }
        var first = false
        if !t.skipping, t.pending + bytes > buffer { t.skipping = true; first = true }
        if t.skipping {
            if !sound { t.dropped += 1 }
            t.pl.unlock()
            if first { failed(t, "waiting", Recording.problem("the disk is too slow or not answering")) }
            return
        }
        t.pending += bytes
        t.pl.unlock()
        t.q.async {
            job()
            t.pl.lock(); t.pending -= bytes; t.pl.unlock()
        }
    }

    public func params(_ id: String, _ codec: RTSPClient.Codec, _ sets: [Data]) {
        tl.lock(); latest[id] = (codec, sets); tl.unlock()
        guard available else { return }
        let t = track(id)
        t.pl.lock(); t.lastSeen = clock(); t.pl.unlock()
        t.q.async { self.keep(t, codec, sets) }
    }

    /// Notes the video settings a camera is sending, in memory and beside its video. Writing queue only.
    private func keep(_ t: Track, _ codec: RTSPClient.Codec, _ sets: [Data]) {
        guard !t.isDead else { return }
        t.want = (codec, sets)
        t.lock.lock()
        // A reconnect usually brings the same sets again, and a camera that flips between two keeps bringing the
        // same two: settings seen before are used again, never noted twice.
        if let i = t.params.firstIndex(where: { $0.0 == codec && $0.1 == sets }) { t.using = i; t.lock.unlock(); return }
        let full = t.params.count >= Int(Int16.max)
        let all = t.params + [(codec, sets)]
        t.lock.unlock()
        if full { failed(t, "settings", Recording.problem("the camera has changed its video settings too many times")); return }
        do {
            try fault?(t.id, "settings")
            try makeFolder(t)
            // The whole list is written afresh and swapped into place, so a disk that fills half-way through can
            // never leave a list that ends in a torn entry (everything after such an entry would be lost).
            var d = Data()
            for p in all { d.append(Recording.encodeParams(p.0, p.1)) }
            try Recording.replace(t.par, with: d)
        } catch { failed(t, "settings", error); return }       // not noted in memory either: frames must never point at settings that are not on disk
        t.lock.lock(); t.params = all; t.using = all.count - 1; t.lock.unlock()
    }

    /// Whether the settings noted for a track are the ones its camera is sending now.
    /// (Those are the ones that reached the writing queue before the frame in hand, not the newest the camera has
    /// announced: with video waiting for the disk, the two differ, and each frame must be filed under its own.)
    private func current(_ t: Track) -> Bool {
        guard let l = t.want else { return true }
        t.lock.lock(); defer { t.lock.unlock() }
        guard t.using >= 0, t.using < t.params.count else { return false }
        return t.params[t.using].0 == l.0 && t.params[t.using].1 == l.1
    }

    /// Puts `d` in place of a file so that after a power cut the file is either the old one or the new one, whole:
    /// written beside it, forced onto the disk, then renamed over it.
    private static func replace(_ u: URL, with d: Data) throws {
        let tmp = u.appendingPathExtension("new")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let h = try FileHandle(forWritingTo: tmp)
        do { try h.truncate(atOffset: 0); try h.write(contentsOf: d); try h.synchronize(); try h.close() }
        catch { try? h.close(); try? FileManager.default.removeItem(at: tmp); throw error }
        guard rename(tmp.path, u.path) == 0 else {
            let e = errno
            try? FileManager.default.removeItem(at: tmp)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(e))
        }
        // and the folder's own record of the swap is forced out too, or a power cut could bring the old file back
        let dfd = open(u.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        if dfd >= 0 { fsync(dfd); close(dfd) }
    }

    public func endSegment(_ id: String) {
        let t = track(id)
        t.pl.lock(); t.previousArrival = nil; t.pl.unlock()
        t.q.async {
            t.videoClock = MediaClock()
            t.audioClock = MediaClock()
            self.shut(t)
        }
    }

    public func append(_ id: String, _ nals: [Data], key: Bool, rtp: UInt32? = nil, at timestamp: Double? = nil) {
        guard available else { return }
        let t = track(id)
        let now = timestamp ?? clock()
        t.pl.lock()
        if let previous = t.previousArrival, now - previous > 1 {
            t.pauses += 1
            t.longestPause = max(t.longestPause, now - previous)
        }
        t.previousArrival = now
        t.lastSeen = now
        t.pl.unlock()
        queue(t, bytes: nals.reduce(0) { $0 + $1.count + 4 }, key: key) {
            let stamp = t.videoClock.stamp(rtp, rate: 90_000, arrival: now)
            self.write(t, nals, key, stamp, arrived: now)
        }
    }

    /// Writing queue only.
    private func write(_ t: Track, _ nals: [Data], _ key: Bool, _ now: Double, arrived: Double) {
        guard !t.isDead, let ch = Recording.chunk(at: now) else { return }
        if key, !current(t) {
            // The settings were cleared out with old video, or could not be saved when they arrived. Until they are
            // on disk nothing more of this camera is kept: frames must never be filed under the wrong settings.
            if let l = t.want { keep(t, l.0, l.1) }
            if !current(t) { shut(t); return }
        }
        t.lock.lock(); let pc = t.using < t.params.count ? t.using + 1 : 0; t.lock.unlock()      // one more than the settings in use
        guard pc > 0 else { return }
        if t.fh == nil || t.ix == nil || (key && (ch > t.open || t.off > Recording.chunkMax)) {
            guard key else { return }                                   // every piece starts with a complete picture
            // The clock may have been put back. A piece never goes back to an earlier one; and one that has outgrown
            // its offsets moves on to the next number.
            var c = max(ch, t.open)
            if t.fh != nil, c == t.open, t.off > Recording.chunkMax { c += 1 }
            shut(t)
            t.lock.lock(); t.opening = c; t.lock.unlock()             // from here on housekeeping leaves this piece alone
            let u = t.bin(c), iu = t.idx(c)
            var resumed = [Frame]()
            var end: UInt64 = 0
            do {
                try fault?(t.id, "open")
                try makeFolder(t)
                // after a restart inside the same ten minutes the piece is already there: carry on at its end
                if FileManager.default.fileExists(atPath: iu.path) { resumed = Recording.readIndex(iu, chunk: c, binSize: Recording.size(u)) }
                if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
                if !FileManager.default.fileExists(atPath: iu.path) { FileManager.default.createFile(atPath: iu.path, contents: nil) }
                let fh = try FileHandle(forWritingTo: u), ix = try FileHandle(forWritingTo: iu)
                t.fh = fh; t.ix = ix
                // A crash can leave the index short of the video, or the video short of a whole frame. Both files are
                // cut back to the last frame that is completely there, so nothing torn is ever played.
                end = resumed.last.map { UInt64($0.off) + UInt64($0.size) } ?? 0
                try fh.truncate(atOffset: end); try fh.seekToEnd()
                try ix.truncate(atOffset: UInt64(resumed.count * Recording.recLen)); try ix.seekToEnd()
            } catch { shut(t); failed(t, "open", error); return }
            t.open = c
            t.off = UInt32(truncatingIfNeeded: end)
            t.lastT = resumed.last?.t ?? 0
            t.synced = now
            t.soundEnd = Recording.soundEnd(t.aud(c))
            t.lock.lock()
            if t.chunk >= 0, t.chunk != c, !t.current.isEmpty { t.cache.insert((t.chunk, t.current), at: 0); if t.cache.count > 4 { t.cache.removeLast() } }
            t.chunk = c
            t.covered[c] = nil             // a piece carried on after a restart no longer ends where it was found to
            t.current = resumed
            if !t.chunks.contains(c) { t.chunks.append(c); t.chunks.sort() }
            if t.since == 0 { t.since = now }
            t.lock.unlock()
        }
        guard let fh = t.fh, let ix = t.ix else { return }
        var buf = Data()
        for n in nals {
            var be = UInt32(n.count).bigEndian
            withUnsafeBytes(of: &be) { buf.append(contentsOf: $0) }
            buf.append(n)
        }
        // times in a piece never run backwards, whatever the clock does: readers search them
        let tt = max(now, t.lastT)
        let ro = t.off, rs = UInt32(buf.count), rp = Int16(pc - 1)
        var rec = Data(capacity: Recording.recLen)
        withUnsafeBytes(of: tt) { rec.append(contentsOf: $0) }
        withUnsafeBytes(of: ro) { rec.append(contentsOf: $0) }
        withUnsafeBytes(of: rs) { rec.append(contentsOf: $0) }
        rec.append(key ? 1 : 0)
        withUnsafeBytes(of: rp) { rec.append(contentsOf: $0) }
        do {
            try fault?(t.id, "write")
            try fh.write(contentsOf: buf)
            try fault?(t.id, "index")
            try ix.write(contentsOf: rec)
        } catch {
            // The disk filled up or went away. Whatever part of this frame got there is cut off when the piece is
            // next opened; housekeeping works out what happened to the disk.
            shut(t); failed(t, "write", error)
            return
        }
        t.off += rs
        t.lastT = tt
        t.lock.lock()
        t.current.append(Frame(t: tt, chunk: t.open, i: Int32(t.current.count), off: ro, size: rs, key: key, pv: rp))
        t.written += Int64(rs)
        t.lastWrite = arrived
        t.lock.unlock()
        count(Int64(rs) + Int64(Recording.recLen))
        if abs(now - t.synced) >= 5 {
            // what a power cut can cost is bounded: a few seconds, not whatever the system had not got round to
            t.synced = now
            do { try fh.synchronize(); try ix.synchronize(); try t.ah?.synchronize() } catch { shut(t); failed(t, "write", error) }
        }
    }

    /// Which ten-minute piece a moment falls in; nil for a moment that is not a real time at all.
    static func chunk(at time: Double) -> Int32? {
        guard time.isFinite, time >= 0, time < 1e12 else { return nil }
        return Int32(time / Recording.chunkLen)
    }

    /// Where the last whole packet of a sound file ends: a crash, or a disk that filled, can leave half a packet
    /// after it, and everything written behind that would be unreadable.
    private static func soundEnd(_ u: URL) -> UInt64 {
        guard let h = try? FileHandle(forReadingFrom: u) else { return 0 }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        var at: UInt64 = 0
        while at + UInt64(soundHead) <= size {
            guard (try? h.seek(toOffset: at + 14)) != nil, let d = try? h.read(upToCount: 2), d.count == 2 else { break }
            let n = UInt64(d[d.startIndex]) | UInt64(d[d.startIndex + 1]) << 8
            guard at + UInt64(soundHead) + n <= size else { break }
            at += UInt64(soundHead) + n
        }
        return at
    }

    // MARK: sound

    /// One packet of recorded sound.
    public struct Sound {
        public let t: Double
        public let format: AudioFormat
        public let data: Data
    }

    private static let soundHead = 16         // time 8, kind 1, channels 1, rate 4, size 2

    /// Sound is kept beside the picture, in a file of its own per chunk, exactly as the camera sent it.
    public func appendAudio(_ id: String, _ f: AudioFormat, _ payload: Data, rtp: UInt32? = nil, at timestamp: Double? = nil) {
        guard available, !payload.isEmpty, payload.count < 65536 else { return }
        let t = track(id)
        let now = timestamp ?? clock()
        queue(t, bytes: payload.count + Recording.soundHead, key: false, sound: true) {
            let stamp = t.audioClock.stamp(rtp, rate: f.rate, arrival: now)
            self.writeSound(t, f, payload, stamp)
        }
    }

    /// Writing queue only.
    private func writeSound(_ t: Track, _ f: AudioFormat, _ payload: Data, _ now: Double) {
        guard !t.isDead, t.fh != nil, t.open >= 0 else { return }       // sound is only kept while the picture is
        var rec = Data(capacity: Recording.soundHead + payload.count)
        // a camera may say anything about its sound: nothing it says is allowed to stop the program
        let rate = UInt32(clamping: f.rate), size = UInt16(clamping: payload.count)
        withUnsafeBytes(of: now) { rec.append(contentsOf: $0) }
        rec.append(f.kind.rawValue); rec.append(UInt8(clamping: f.channels))
        withUnsafeBytes(of: rate) { rec.append(contentsOf: $0) }
        withUnsafeBytes(of: size) { rec.append(contentsOf: $0) }
        rec.append(payload)
        do {
            try fault?(t.id, "sound")
            if t.ah == nil {
                let u = t.aud(t.open)
                if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
                let h = try FileHandle(forWritingTo: u)
                try h.truncate(atOffset: t.soundEnd); try h.seekToEnd()
                t.ah = h
            }
            try t.ah?.write(contentsOf: rec)
        } catch { try? t.ah?.close(); t.ah = nil; failed(t, "sound", error); return }
        t.soundEnd += UInt64(rec.count)
        t.lock.lock(); t.written += Int64(rec.count); t.lock.unlock()
        count(Int64(rec.count))
    }

    /// Reads recorded sound forwards from a moment, a little at a time, for playing back beside the picture.
    public final class SoundReader {
        private let rec: Recording
        private let dir: URL?                     // nil for a camera nothing has been recorded of, or a moment that is not a real time
        private let track: Track?
        private var chunk: Int32
        private var data = [UInt8]()
        private var pos = 0
        private var loaded: Int32 = -1
        private var fileRead: UInt64 = 0          // how much of the chunk's file has been read so far

        init(_ rec: Recording, _ id: String, from t: Double) {
            self.rec = rec
            let tr = rec.known(id), c = Recording.chunk(at: t)
            track = tr
            dir = c == nil ? nil : tr?.dir
            chunk = c ?? 0
            if dir != nil { _ = next(until: t) }      // skip what came before
        }
        private func aud(_ c: Int32) -> URL { dir!.appendingPathComponent("\(c).aud") }

        /// Everything recorded before `time` that has not been handed out yet.
        public func next(until asked: Double) -> [Sound] {
            var out = [Sound]()
            guard dir != nil, asked.isFinite else { return out }
            // never beyond now: a moment far in the future must not send this through every piece until then
            let time = min(asked, rec.clock() + 1)
            while true {
                if loaded != chunk {
                    data = [UInt8]((try? Data(contentsOf: aud(chunk))) ?? Data())
                    pos = 0; loaded = chunk; fileRead = UInt64(data.count)
                } else if chunk >= (Recording.chunk(at: rec.clock()) ?? 0) - 1 {
                    // a chunk that may still be growing: read only what has been added since last time
                    if let h = try? FileHandle(forReadingFrom: aud(chunk)) {
                        if (try? h.seek(toOffset: fileRead)) != nil, let more = try? h.readToEnd(), !more.isEmpty {
                            data.removeFirst(pos); pos = 0                       // what has been played is let go
                            data.append(contentsOf: more)
                            fileRead += UInt64(more.count)
                        }
                        try? h.close()
                    }
                }
                while pos + Recording.soundHead <= data.count {
                    let t = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos, as: Double.self) }
                    if t >= time { return out }
                    let size = Int(data[pos + 14]) | Int(data[pos + 15]) << 8
                    guard pos + Recording.soundHead + size <= data.count else { break }
                    let rate = Int(data[pos + 10]) | Int(data[pos + 11]) << 8 | Int(data[pos + 12]) << 16 | Int(data[pos + 13]) << 24
                    if let kind = AudioFormat.Kind(rawValue: data[pos + 8]) {
                        let p = pos + Recording.soundHead
                        out.append(Sound(t: t, format: AudioFormat(kind: kind, rate: rate, channels: Int(data[pos + 9])), data: Data(data[p..<(p + size)])))
                    }
                    pos += Recording.soundHead + size
                }
                // this chunk is used up: move on if the moment asked for lies beyond it
                // (straight to the next piece there is: a reader started long before the first recording must not
                // open a file for every ten minutes in between)
                guard Double(chunk + 1) * Recording.chunkLen <= time, let tr = track else { return out }
                tr.lock.lock(); let n = tr.chunks.first { $0 > chunk }; tr.lock.unlock()
                guard let n, Double(n) * Recording.chunkLen <= time else { return out }
                chunk = n
            }
        }
    }

    public func soundReader(_ id: String, from t: Double) -> SoundReader { SoundReader(self, id, from: t) }

    // MARK: reading

    private static func size(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }

    private static func readIndex(_ u: URL, chunk: Int32, binSize: Int64) -> [Frame] {
        guard let d = try? Data(contentsOf: u) else { return [] }
        var out = [Frame]()
        out.reserveCapacity(d.count / recLen)
        d.withUnsafeBytes { raw in
            var o = 0
            var last = 0.0
            while o + recLen <= raw.count {
                let t = raw.loadUnaligned(fromByteOffset: o, as: Double.self)
                let off = raw.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self)
                let sz = raw.loadUnaligned(fromByteOffset: o + 12, as: UInt32.self)
                let key = raw[o + 16] != 0
                let pv = raw.loadUnaligned(fromByteOffset: o + 17, as: Int16.self)
                o += recLen
                guard Int64(off) + Int64(sz) <= binSize, pv >= 0, t >= last else { break }      // anything that does not add up ends the piece
                out.append(Frame(t: t, chunk: chunk, i: Int32(out.count), off: off, size: sz, key: key, pv: pv))
                last = t
            }
        }
        return out
    }

    /// The frames of one piece. An index that is not in memory is read from disk with no lock held: a slow disk
    /// under someone looking back must never hold up the camera being written.
    private func frames(_ t: Track, _ chunk: Int32) -> [Frame] {
        t.lock.lock()
        if chunk == t.chunk { let f = t.current; t.lock.unlock(); return f }
        if let k = t.cache.firstIndex(where: { $0.0 == chunk }) {
            let hit = t.cache.remove(at: k)
            t.cache.insert(hit, at: 0)
            t.lock.unlock()
            return hit.1
        }
        let have = t.chunks.contains(chunk)
        t.lock.unlock()
        guard have else { return [] }
        let f = Recording.readIndex(t.idx(chunk), chunk: chunk, binSize: Recording.size(t.bin(chunk)))
        t.lock.lock()
        // not kept if it became the piece being written, or was cleared out, while it was being read
        if chunk != t.chunk, t.chunks.contains(chunk), !t.cache.contains(where: { $0.0 == chunk }) {
            t.cache.insert((chunk, f), at: 0)
            if t.cache.count > 4 { t.cache.removeLast() }
        }
        t.lock.unlock()
        return f
    }

    /// The stretches of a camera's recording between two moments, oldest first: where pictures follow one another
    /// with no more than five seconds between them.
    ///
    /// A finished piece is read once and what it holds is remembered. Reading takes time when there are days of
    /// pieces nobody has asked about yet, so a call reads for a third of a second at most, the newest first, and
    /// takes any piece it has not got to as whole; asking again later gets the rest exactly.
    public func spans(_ id: String, from: Double, to: Double) -> [(start: Double, end: Double)] {
        guard let t = known(id), to > from else { return [] }
        t.lock.lock()
        let all = t.chunks.filter { Double($0 + 1) * Recording.chunkLen > from && Double($0) * Recording.chunkLen < to }
        let open = t.chunk
        var known = t.covered
        if known.count > t.chunks.count + 64 { let have = Set(t.chunks); t.covered = t.covered.filter { have.contains($0.key) }; known = t.covered }
        t.lock.unlock()
        func stretches(_ f: [Frame]) -> [(Double, Double)] {
            var out = [(Double, Double)]()
            for x in f { if let l = out.last, x.t - l.1 <= 5, x.t >= l.1 { out[out.count - 1].1 = x.t } else { out.append((x.t, x.t)) } }
            return out
        }
        let began = Date()
        var per = [Int32: [(Double, Double)]]()
        for c in all.reversed() {
            if c == open { per[c] = stretches(frames(t, c)); continue }
            if let k = known[c] { per[c] = k; continue }
            guard Date().timeIntervalSince(began) < 0.3 else { per[c] = [(Double(c) * Recording.chunkLen, Double(c + 1) * Recording.chunkLen)]; continue }
            let found = stretches(Recording.readIndex(t.idx(c), chunk: c, binSize: Recording.size(t.bin(c))))
            per[c] = found
            t.lock.lock(); if c != t.chunk, t.chunks.contains(c) { t.covered[c] = found }; t.lock.unlock()
        }
        var out = [(start: Double, end: Double)]()
        for c in all { for s in per[c] ?? [] where s.1 > from && s.0 < to {
            if let l = out.last, s.0 - l.end <= 5 { out[out.count - 1].end = max(l.end, s.1) } else { out.append((s.0, s.1)) }
        } }
        return out
    }

    /// A camera's recording between two moments as rows, oldest first: the stretches of `spans`, cut where one
    /// ten-minute piece on disk ends and the next begins, each with its share of that piece's size.
    public func pieces(_ id: String, from: Double, to: Double) -> [(start: Double, end: Double, bytes: Int64)] {
        guard let t = known(id) else { return [] }
        var cut = [(chunk: Int32, start: Double, end: Double)]()
        for s in spans(id, from: from, to: to) {
            var a = s.start
            while a < s.end, let c = Recording.chunk(at: a) {
                let b = min(s.end, Double(c + 1) * Recording.chunkLen)
                guard b > a else { break }
                cut.append((c, a, b))
                a = b
            }
        }
        var held = [Int32: Double](), sizes = [Int32: Int64]()
        for x in cut { held[x.chunk, default: 0] += x.end - x.start }
        return cut.map { x in
            let size = sizes[x.chunk] ?? Recording.size(t.bin(x.chunk))
            sizes[x.chunk] = size
            let all = held[x.chunk] ?? 0
            return (x.start, x.end, all > 0 ? Int64(Double(size) * (x.end - x.start) / all) : 0)
        }
    }

    /// The last complete picture recorded at or before `time`, looking back at most twenty minutes.
    public func keyframe(_ id: String, atOrBefore time: Double) -> Frame? {
        guard let t = known(id), var c = Recording.chunk(at: time) else { return nil }
        for _ in 0..<3 {
            let f = frames(t, c)
            var lo = 0, hi = f.count
            while lo < hi { let m = (lo + hi) / 2; if f[m].t <= time { lo = m + 1 } else { hi = m } }
            var i = lo - 1
            while i >= 0 { if f[i].key { return f[i] }; i -= 1 }
            c -= 1
        }
        return nil
    }

    /// The frame recorded straight after `f`, in the same piece or the next one.
    public func next(_ id: String, after f: Frame) -> Frame? {
        guard let t = known(id) else { return nil }
        let cur = frames(t, f.chunk)
        if Int(f.i) + 1 < cur.count { return cur[Int(f.i) + 1] }
        t.lock.lock(); let n = t.chunks.first(where: { $0 > f.chunk }); t.lock.unlock()
        guard let n else { return nil }
        return frames(t, n).first
    }

    /// The parts of a stored frame, read back from disk. nil when its piece has been cleared out meanwhile, or when
    /// what is on disk is not a whole frame.
    public func read(_ id: String, _ f: Frame) -> [Data]? {
        guard let t = known(id), let fh = try? FileHandle(forReadingFrom: t.bin(f.chunk)) else { return nil }
        defer { try? fh.close() }
        return Recording.frame(fh, f)
    }

    private static func frame(_ fh: FileHandle, _ f: Frame) -> [Data]? {
        guard (try? fh.seek(toOffset: UInt64(f.off))) != nil, let d = try? fh.read(upToCount: Int(f.size)), d.count == Int(f.size) else { return nil }
        let nals = Recording.split(d)
        guard !nals.isEmpty, nals.reduce(0, { $0 + $1.count + 4 }) == d.count else { return nil }
        return nals
    }

    /// Reads stored frames back for one viewer, who takes them in order. The piece in hand stays open from one frame
    /// to the next, so playing opens a file once every ten minutes and not once for every picture. One viewer, one
    /// reader: it is not to be shared between threads.
    public final class FrameReader {
        private let rec: Recording, id: String
        private var chunk: Int32?
        private var fh: FileHandle?

        fileprivate init(_ rec: Recording, _ id: String) { self.rec = rec; self.id = id }
        deinit { try? fh?.close() }

        /// The parts of a stored frame, as `Recording.read` gives them. nil when its piece cannot be opened, or when
        /// what is on disk is not a whole frame.
        public func read(_ f: Frame) -> [Data]? {
            if chunk != f.chunk || fh == nil {
                try? fh?.close()
                chunk = f.chunk
                fh = rec.known(id).flatMap { try? FileHandle(forReadingFrom: $0.bin(f.chunk)) }
            }
            return fh.flatMap { Recording.frame($0, f) }
        }
    }

    public func frameReader(_ id: String) -> FrameReader { FrameReader(self, id) }

    /// A stored frame (each part prefixed with its length) back into its parts.
    public static func split(_ d: Data) -> [Data] {
        var nals = [Data]()
        var i = 0
        while i + 4 <= d.count {
            let n = Int(d[d.startIndex + i]) << 24 | Int(d[d.startIndex + i + 1]) << 16 | Int(d[d.startIndex + i + 2]) << 8 | Int(d[d.startIndex + i + 3])
            i += 4
            guard n > 0, i + n <= d.count else { break }
            nals.append(d.subdata(in: (d.startIndex + i)..<(d.startIndex + i + n)))
            i += n
        }
        return nals
    }

    /// The newest complete picture of a camera (for a still image of it).
    public func latestKeyframe(_ id: String) -> Frame? { keyframe(id, atOrBefore: clock() + 1) }

    public func paramSet(_ id: String, _ pv: Int16) -> (RTSPClient.Codec, [Data])? {
        guard let t = known(id) else { return nil }
        t.lock.lock(); defer { t.lock.unlock() }
        return Int(pv) < t.params.count && pv >= 0 ? t.params[Int(pv)] : nil
    }

    /// Roughly the earliest recorded moment (the start of the oldest piece on disk).
    public func start() -> Double {
        tl.lock(); let all = Array(tracks.values); tl.unlock()
        var s = clock()
        for t in all { t.lock.lock(); if let c = t.chunks.first { s = min(s, Double(c) * Recording.chunkLen) }; t.lock.unlock() }
        return s
    }

    // MARK: space

    /// How much one day of recording takes, from what the cameras have actually been sending since launch.
    /// nil until there has been a minute to measure.
    public func bytesPerDay() -> Int64? {
        tl.lock(); let all = Array(tracks.values); tl.unlock()
        let now = clock()
        var rate = 0.0, measured = false
        for t in all {
            t.lock.lock()
            if t.since > 0, now - t.since >= 60 { rate += Double(t.written) / (now - t.since); measured = true }
            t.lock.unlock()
        }
        return measured ? Int64(rate * 86_400) : nil
    }

    /// Free space Camdwell never eats into: recorders that fill a disk to the last byte break it for everything else.
    /// 5 GB or a twentieth of the disk, whichever is more; on a small disk, where 5 GB would be most or all of it, a quarter.
    public static func reserve(total: Int64) -> Int64 { max(min(5_000_000_000, total / 4), total / 20) }

    /// Deletes one piece. False when the disk would not let it go.
    private func remove(_ t: Track, _ chunk: Int32) -> Bool {
        let fm = FileManager.default
        var freed: Int64 = 0
        var gone = true
        for u in [t.bin(chunk), t.idx(chunk), t.aud(chunk)] where fm.fileExists(atPath: u.path) {
            let size = Recording.size(u)
            do { try fault?(t.id, "delete"); try fm.removeItem(at: u); freed += size }
            catch { if fm.fileExists(atPath: u.path) { gone = false } }       // gone anyway (deleted from under us) is as good
        }
        count(-freed)
        guard gone else { return false }
        t.lock.lock()
        t.chunks.removeAll { $0 == chunk }
        t.cache.removeAll { $0.0 == chunk }
        t.lock.unlock()
        return true
    }

    /// Every half minute: notice a disk that went away or came back, drop video older than the chosen number of
    /// days, and if the disk is nearly full drop the oldest video early.
    private func housekeeping() {
        defer { notePlace() }
        sl.lock(); let spare = scratch, r = root, a = isAvailable, want = wanted; sl.unlock()
        if spare {
            // The other copy may have gone (an old one still closing down as this one started): then the real folder is taken up.
            let fd = open(want.appendingPathComponent(".lock").path, O_RDWR | O_CLOEXEC)
            guard fd >= 0 else { return }
            let free = flock(fd, LOCK_EX | LOCK_NB) == 0
            close(fd)
            if free {
                print("rec: \(want.path) is free again; recording moves back to it (what was recorded meanwhile stays in \(r.path))"); fflush(stdout)
                sl.lock(); root = want; sl.unlock(); openRoot()
            }
            return
        }
        let ok = reachable(r)
        if ok != a { openRoot(); return }
        guard ok else { return }
        let now = clock()
        let keepFrom = Int32((now - max(days(), 0.04) * 86_400) / Recording.chunkLen)
        tl.lock(); let all = tracks; tl.unlock()
        var stuck = Set<String>()                 // pieces the disk would not let go of: left alone, and said out loud
        var slow = false
        for t in all.values {
            t.pl.lock(); if t.skipping { slow = true }; t.pl.unlock()
            t.lock.lock()
            let old = t.chunks.filter { $0 < keepFrom && $0 != t.chunk && $0 != t.opening }
            let idle = now - t.lastWrite > Recording.chunkLen
            let open = t.chunk >= 0
            t.lock.unlock()
            for c in old where !remove(t, c) { stuck.insert("\(t.id)/\(c)") }
            guard idle else { continue }
            t.lock.lock(); let empty = t.chunks.isEmpty; t.lock.unlock()      // asked after the clearing out: its last piece may just have gone
            // A camera that has sent nothing for ten minutes (switched off, or removed) has its files closed, so
            // that its last piece ages out like any other; and once nothing of it is left, no folder is left behind.
            // Done in the camera's own writing queue, so it can never cross a frame that arrives at that very moment.
            if open || empty {
                t.q.async {
                    guard !t.isDead else { return }
                    t.lock.lock(); let quiet = self.clock() - t.lastWrite > Recording.chunkLen; t.lock.unlock()
                    guard quiet else { return }
                    self.shut(t)
                    t.open = -1; t.off = 0
                    t.lock.lock()
                    if t.chunk >= 0, !t.current.isEmpty { t.cache.insert((t.chunk, t.current), at: 0); if t.cache.count > 4 { t.cache.removeLast() } }
                    t.chunk = -1; t.opening = -1; t.current = []
                    let none = t.chunks.isEmpty
                    if none { t.params = []; t.using = -1 }
                    t.lock.unlock()
                    guard none else { return }
                    try? FileManager.default.removeItem(at: t.par)
                    rmdir(t.dir.path)                                   // only ever an empty folder
                    // A camera that has not sent anything either is gone (removed, or switched off for good): it is
                    // forgotten altogether. One that is still sending, with nothing kept of it, stays known.
                    t.pl.lock(); let silent = self.clock() - t.lastSeen > Recording.chunkLen; t.pl.unlock()
                    guard silent else { return }
                    self.tl.lock()
                    if self.tracks[t.id] === t { self.tracks[t.id] = nil }      // (its settings stay known: see `track`)
                    self.tl.unlock()
                    t.lock.lock(); t.dead = true; t.lock.unlock()
                }
            }
        }
        var (free, size) = Recording.space(r)
        let floor = Recording.reserve(total: size)
        var early = 0
        while free < floor, early < 500 {
            // the oldest piece of all goes first, whichever camera it belongs to
            var oldest: (Track, Int32)?
            for t in all.values {
                t.lock.lock()
                if let c = t.chunks.first(where: { $0 != t.chunk && $0 != t.opening && !stuck.contains("\(t.id)/\($0)") }), c < (oldest?.1 ?? Int32.max) { oldest = (t, c) }
                t.lock.unlock()
            }
            guard let o = oldest else { break }
            let gain = Recording.size(o.0.bin(o.1)) + Recording.size(o.0.aud(o.1))
            guard remove(o.0, o.1) else { stuck.insert("\(o.0.id)/\(o.1)"); continue }
            // a network disk can take a while to own up to the space it got back, so the larger figure is believed
            free = max(free + gain, Recording.space(r).free)
            early += 1
        }
        sl.lock()
        if slow { troubleAt = now; if trouble.isEmpty { trouble = "the disk is too slow or not answering" } }      // still letting frames go
        let why = trouble, recent = now - troubleAt < 90 && now >= troubleAt
        sl.unlock()
        let short = early > 0 || free < floor
        let n: String
        if recent { n = Recording.sorry(why) }
        else if !stuck.isEmpty { n = "Camdwell could not clear out old video on the recording disk, so it may fill up. Check that the disk can be written to." }
        else if short { n = "The recording disk is nearly full, so Camdwell is keeping fewer days than you asked for. Choose a larger disk or fewer days in Settings." }
        else { n = "" }
        setNotice(n)
    }

    /// Deletes everything recorded so far. Recording carries on from each camera's next complete picture.
    /// Each camera's video is deleted in its own writing queue, so it cannot cross a frame being written.
    public func wipe() {
        tl.lock(); let all = tracks; tl.unlock()
        let done = DispatchGroup()
        let off = Called()                        // set if the disk does not answer: what has not started by then is not done later
        for t in all.values {
            done.enter()
            t.q.async {
                defer { done.leave() }
                guard !off.isSet else { return }
                self.shut(t)
                t.open = -1; t.off = 0; t.lastT = 0
                var left = Set<Int32>()                // pieces the disk would not let go of are still there, and still known
                defer { t.lock.lock(); t.chunk = -1; t.opening = -1; t.current = []; t.cache = []; t.chunks = left.sorted(); t.lock.unlock() }
                var freed: Int64 = 0
                for f in (try? FileManager.default.contentsOfDirectory(at: t.dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                where ["bin", "idx", "aud"].contains(f.pathExtension) && Int32(f.deletingPathExtension().lastPathComponent) != nil {
                    let size = Recording.size(f)
                    do { try self.fault?(t.id, "delete"); try FileManager.default.removeItem(at: f); freed += size }
                    catch {
                        self.failed(t, "delete", error)
                        if f.pathExtension == "bin", let c = Int32(f.deletingPathExtension().lastPathComponent) { left.insert(c) }
                    }
                }
                self.count(-freed)
            }
        }
        if done.wait(timeout: .now() + wipeWait) == .timedOut {
            off.set()
            setNotice("The recording disk is not answering, so the recording could not be deleted yet.")
        }
    }

    public func health() -> [Health] {
        tl.lock(); let all = tracks; tl.unlock()
        return all.values.map { t in
            t.pl.lock(); let d = t.dropped, pauses = t.pauses, longest = t.longestPause; t.pl.unlock()
            t.lock.lock(); defer { t.lock.unlock() }
            return Health(camera: t.id, pauses: pauses, longestPause: longest, dropped: d, errors: t.errors, lastError: t.lastError, lastErrorAt: t.lastErrorAt, lastWrite: t.lastWrite)
        }.sorted { $0.camera < $1.camera }
    }

    // MARK: for tests

    /// Runs the half-minute housekeeping now, and returns when it has finished.
    func housekeepNow() { work.sync { housekeeping() } }
    /// Returns when everything handed over so far has been written (or has failed).
    func drain() {
        work.sync {}
        tl.lock(); let all = tracks; tl.unlock()
        for t in all.values { t.q.sync {} }
        tell.sync {}
    }
}
