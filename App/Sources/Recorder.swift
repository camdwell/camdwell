import Foundation
import CamKit

/// The rolling recording of every camera, kept for a chosen number of days in a folder the user picks: this Mac,
/// an external drive, or a network share. Video is stored exactly as the camera sent it (no re-encoding), in
/// ten-minute pieces, each with a small index beside it, so days of video cost no memory: an index is read only
/// when someone looks at that stretch of time.
///
/// Rules borrowed from long-running recorders (Frigate, Scrypted NVR): the oldest video goes first; when the
/// disk runs low the recording shrinks rather than stops; and a missing disk pauses recording visibly instead of
/// quietly filling the Mac's own disk.
final class Recorder: ObservableObject {
    static let shared = Recorder()

    /// One recorded frame: where it is on disk and when it was received.
    struct Frame {
        let t: Double
        let chunk: Int32
        let i: Int32            // position within the chunk
        let off: UInt32
        let size: UInt32
        let key: Bool
        let pv: Int16           // which parameter set decodes it
    }

    private final class Track {
        let lock = NSLock()
        var params = [(RTSPClient.Codec, [Data])]()
        var chunks = [Int32]()                    // every chunk on disk, ascending
        var chunk: Int32 = -1                     // the one being written
        var current = [Frame]()
        var fh: FileHandle?
        var ix: FileHandle?
        var off: UInt32 = 0
        var cache = [(Int32, [Frame])]()          // a few recently read chunks, newest first
        var written: Int64 = 0                    // bytes since launch, for the space estimate
        var since = 0.0
    }

    /// What the settings window shows about the place being recorded to.
    struct Place {
        var path: String
        var volume: String
        var available: Bool
        var freeBytes: Int64
        var totalBytes: Int64
        var network: Bool
    }

    static let chunkLen = 600.0
    private static let recLen = 19            // time 8, offset 4, size 4, key 1, parameter set 2
    private var root: URL
    private var tracks = [String: Track]()
    private let tl = NSLock()
    private var total: Int64 = 0
    private var lockFD: Int32 = -1
    private let work = DispatchQueue(label: "recorder.housekeeping", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var scratch = false               // a second copy of the app (tests) records into a throw-away folder

    /// False while the chosen disk is not connected: nothing is recorded then.
    @Published private(set) var available = true
    /// A sentence for the user when something about the recording needs their attention; empty otherwise.
    @Published private(set) var notice = ""

    var bytesOnDisk: Int64 { tl.lock(); defer { tl.unlock() }; return total }
    var days: Double { max(UserDefaults.standard.double(forKey: "recDays"), 0.04) }

    static var defaultFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Homestead Cameras Recordings.noindex", isDirectory: true)
    }

    /// The folder for a place the user picked. Recordings go in a folder of their own whose name ends in ".noindex",
    /// which keeps Spotlight from indexing thousands of video pieces.
    static func folder(inside picked: URL) -> URL {
        picked.lastPathComponent.hasSuffix(".noindex") ? picked : picked.appendingPathComponent("Homestead Cameras Recordings.noindex", isDirectory: true)
    }

    private init() {
        let fm = FileManager.default
        root = UserDefaults.standard.string(forKey: "recFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Recorder.defaultFolder
        // the earlier version kept its recording in the Caches folder: that is no longer used
        try? fm.removeItem(at: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Homestead Cameras/rec"))
        open()
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now() + 20, repeating: 30)
        t.setEventHandler { [weak self] in self?.housekeeping() }
        t.resume()
        timer = t
    }

    // MARK: where

    private func volumeRoot(_ u: URL) -> URL? { (try? u.resourceValues(forKeys: [.volumeURLKey]))?.volume }

    /// Whether the folder can be used right now. A folder on a drive that is not plugged in (or a share that is not
    /// connected) must not be created on the Mac's own disk under the same path.
    private func reachable(_ u: URL) -> Bool {
        let parts = u.standardizedFileURL.pathComponents
        if parts.count > 2, parts[1] == "Volumes" {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: "/Volumes/" + parts[2], isDirectory: &isDir), isDir.boolValue else { return false }
        }
        return (try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)) != nil && FileManager.default.isWritableFile(atPath: u.path)
    }

    private func open() {
        tl.lock()
        for t in tracks.values { t.lock.lock(); try? t.fh?.close(); try? t.ix?.close(); t.fh = nil; t.ix = nil; t.lock.unlock() }
        tracks = [:]; total = 0
        tl.unlock()
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
        let ok = reachable(root)
        if ok {
            let fd = Darwin.open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
            if fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 { lockFD = fd; scratch = false; scan() }
            else {
                if fd >= 0 { close(fd) }
                scratch = true
                root = FileManager.default.temporaryDirectory.appendingPathComponent("homestead-rec-\(getpid())", isDirectory: true)
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            }
        }
        setState(available: ok || scratch, notice: ok || scratch ? "" : "The disk chosen for recordings is not connected, so nothing is being recorded. Connect it, or choose another place in Settings.")
    }

    private func setState(available a: Bool, notice n: String) {
        DispatchQueue.main.async { if self.available != a { self.available = a }; if self.notice != n { self.notice = n } }
    }

    /// Finds what is already recorded: only file names and sizes are read here, never the video or its indexes.
    private func scan() {
        let fm = FileManager.default
        var sum: Int64 = 0
        var found = [String: Track]()
        for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let t = Track()
            if let d = try? Data(contentsOf: dir.appendingPathComponent("params.par")) { t.params = Recorder.decodeParams(d) }
            var cs = Set<Int32>()
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? [] where f.pathExtension == "bin" {
                guard let c = Int32(f.deletingPathExtension().lastPathComponent) else { continue }
                cs.insert(c)
                sum += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
            t.chunks = cs.sorted()
            if !t.params.isEmpty, !t.chunks.isEmpty { found[dir.lastPathComponent] = t }
        }
        tl.lock(); tracks = found; total = sum; tl.unlock()
        print(String(format: "rec: %.2f GB already recorded in %@ (%d cameras)", Double(sum) / 1e9, root.path, found.count)); fflush(stdout)
    }

    /// Moves recording to another folder. What was recorded in the old folder stays there, untouched.
    func use(folder: URL?) {
        if let folder { UserDefaults.standard.set(folder.path, forKey: "recFolder") } else { UserDefaults.standard.removeObject(forKey: "recFolder") }
        work.async {
            self.root = folder ?? Recorder.defaultFolder
            self.open()
        }
    }

    var place: Place {
        let shown = scratch ? (UserDefaults.standard.string(forKey: "recFolder").map { URL(fileURLWithPath: $0) } ?? Recorder.defaultFolder) : root
        let probe = reachable(shown) ? shown : shown.deletingLastPathComponent()
        let v = try? probe.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey, .volumeIsLocalKey])
        let free = v?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil } ?? Int64(v?.volumeAvailableCapacity ?? 0)
        return Place(path: shown.path, volume: v?.volumeName ?? "?", available: available, freeBytes: free, totalBytes: Int64(v?.volumeTotalCapacity ?? 0), network: v?.volumeIsLocal == false)
    }

    // MARK: writing

    private func dir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    func url(_ id: String, _ chunk: Int32) -> URL { dir(id).appendingPathComponent("\(chunk).bin") }
    private func idxURL(_ id: String, _ chunk: Int32) -> URL { dir(id).appendingPathComponent("\(chunk).idx") }

    private func track(_ id: String) -> Track {
        tl.lock(); defer { tl.unlock() }
        if let t = tracks[id] { return t }
        let t = Track(); tracks[id] = t; return t
    }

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

    func params(_ id: String, _ codec: RTSPClient.Codec, _ sets: [Data]) {
        guard available else { return }
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        if let l = t.params.last, l.0 == codec, l.1 == sets { return }        // a reconnect usually brings the same sets again
        t.params.append((codec, sets))
        try? FileManager.default.createDirectory(at: dir(id), withIntermediateDirectories: true)
        let u = dir(id).appendingPathComponent("params.par")
        if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
        if let h = try? FileHandle(forWritingTo: u) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Recorder.encodeParams(codec, sets))
            try? h.close()
        }
    }

    func append(_ id: String, _ nals: [Data], key: Bool) {
        guard available else { return }
        let t = track(id)
        let now = Date().timeIntervalSince1970
        t.lock.lock(); defer { t.lock.unlock() }
        guard !t.params.isEmpty else { return }
        let ch = Int32(now / Recorder.chunkLen)
        if t.fh == nil || (ch != t.chunk && key) {
            guard key else { return }                                   // every piece starts with a complete picture
            try? t.fh?.close(); try? t.ix?.close()
            if t.chunk >= 0, !t.current.isEmpty { t.cache.insert((t.chunk, t.current), at: 0); if t.cache.count > 4 { t.cache.removeLast() } }
            try? FileManager.default.createDirectory(at: dir(id), withIntermediateDirectories: true)
            let u = url(id, ch), iu = idxURL(id, ch)
            // after a restart inside the same ten minutes the piece is already there: carry on at its end
            let resumed = FileManager.default.fileExists(atPath: iu.path) ? Recorder.readIndex(iu, chunk: ch, binSize: Recorder.size(u)) : []
            if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
            if !FileManager.default.fileExists(atPath: iu.path) { FileManager.default.createFile(atPath: iu.path, contents: nil) }
            t.fh = try? FileHandle(forWritingTo: u)
            t.ix = try? FileHandle(forWritingTo: iu)
            var end: UInt64 = 0
            if let h = t.fh { end = (try? h.seekToEnd()) ?? 0 }
            // an index cut short by a crash is trimmed back to the frames that are really there
            if let h = t.ix { try? h.truncate(atOffset: UInt64(resumed.count * Recorder.recLen)); _ = try? h.seekToEnd() }
            t.chunk = ch
            t.off = UInt32(truncatingIfNeeded: end)
            t.current = resumed
            if t.chunks.last != ch { t.chunks.append(ch) }
            if t.since == 0 { t.since = now }
        }
        guard let fh = t.fh else { return }
        var buf = Data()
        for n in nals {
            var be = UInt32(n.count).bigEndian
            withUnsafeBytes(of: &be) { buf.append(contentsOf: $0) }
            buf.append(n)
        }
        do { try fh.write(contentsOf: buf) } catch {
            // the disk filled up or went away: stop cleanly, and let housekeeping work out which
            try? fh.close(); try? t.ix?.close(); t.fh = nil; t.ix = nil
            return
        }
        var rec = Data(capacity: Recorder.recLen)
        var tt = now, ro = t.off, rs = UInt32(buf.count), rp = Int16(t.params.count - 1)
        withUnsafeBytes(of: &tt) { rec.append(contentsOf: $0) }
        withUnsafeBytes(of: &ro) { rec.append(contentsOf: $0) }
        withUnsafeBytes(of: &rs) { rec.append(contentsOf: $0) }
        rec.append(key ? 1 : 0)
        withUnsafeBytes(of: &rp) { rec.append(contentsOf: $0) }
        try? t.ix?.write(contentsOf: rec)
        t.current.append(Frame(t: now, chunk: t.chunk, i: Int32(t.current.count), off: t.off, size: rs, key: key, pv: rp))
        t.off += rs
        t.written += Int64(rs)
        tl.lock(); total += Int64(rs); tl.unlock()
    }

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

    /// The frames of one piece. Call with the track's lock held.
    private func frames(_ t: Track, _ id: String, _ chunk: Int32) -> [Frame] {
        if chunk == t.chunk { return t.current }
        if let k = t.cache.firstIndex(where: { $0.0 == chunk }) {
            let hit = t.cache.remove(at: k)
            t.cache.insert(hit, at: 0)
            return hit.1
        }
        guard t.chunks.contains(chunk) else { return [] }
        let f = Recorder.readIndex(idxURL(id, chunk), chunk: chunk, binSize: Recorder.size(url(id, chunk)))
        t.cache.insert((chunk, f), at: 0)
        if t.cache.count > 4 { t.cache.removeLast() }
        return f
    }

    /// The last complete picture recorded at or before `time`, looking back at most twenty minutes.
    func keyframe(_ id: String, atOrBefore time: Double) -> Frame? {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        var c = Int32(time / Recorder.chunkLen)
        for _ in 0..<3 {
            let f = frames(t, id, c)
            var lo = 0, hi = f.count
            while lo < hi { let m = (lo + hi) / 2; if f[m].t <= time { lo = m + 1 } else { hi = m } }
            var i = lo - 1
            while i >= 0 { if f[i].key { return f[i] }; i -= 1 }
            c -= 1
        }
        return nil
    }

    /// The frame recorded straight after `f`, in the same piece or the next one.
    func next(_ id: String, after f: Frame) -> Frame? {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        let cur = frames(t, id, f.chunk)
        if Int(f.i) + 1 < cur.count { return cur[Int(f.i) + 1] }
        guard let n = t.chunks.first(where: { $0 > f.chunk }) else { return nil }
        return frames(t, id, n).first
    }

    /// The newest complete picture of a camera (for a still image of it).
    func latestKeyframe(_ id: String) -> Frame? { keyframe(id, atOrBefore: Date().timeIntervalSince1970 + 1) }

    func paramSet(_ id: String, _ pv: Int16) -> (RTSPClient.Codec, [Data])? {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        return Int(pv) < t.params.count && pv >= 0 ? t.params[Int(pv)] : nil
    }

    /// Roughly the earliest recorded moment (the start of the oldest piece on disk).
    func start() -> Double {
        tl.lock(); let all = Array(tracks.values); tl.unlock()
        var s = Date().timeIntervalSince1970
        for t in all { t.lock.lock(); if let c = t.chunks.first { s = min(s, Double(c) * Recorder.chunkLen) }; t.lock.unlock() }
        return s
    }

    // MARK: space

    /// How much one day of recording takes, from what the cameras have actually been sending since launch.
    /// nil until there has been a minute to measure.
    func bytesPerDay() -> Int64? {
        tl.lock(); let all = Array(tracks.values); tl.unlock()
        let now = Date().timeIntervalSince1970
        var rate = 0.0, measured = false
        for t in all {
            t.lock.lock()
            if t.since > 0, now - t.since >= 60 { rate += Double(t.written) / (now - t.since); measured = true }
            t.lock.unlock()
        }
        return measured ? Int64(rate * 86_400) : nil
    }

    /// Free space Homestead never eats into: recorders that fill a disk to the last byte break it for everything else.
    static func reserve(total: Int64) -> Int64 { max(5_000_000_000, total / 20) }

    private func remove(_ id: String, _ t: Track, _ chunk: Int32) {
        let freed = Recorder.size(url(id, chunk))
        try? FileManager.default.removeItem(at: url(id, chunk))
        try? FileManager.default.removeItem(at: idxURL(id, chunk))
        t.chunks.removeAll { $0 == chunk }
        t.cache.removeAll { $0.0 == chunk }
        tl.lock(); total -= freed; tl.unlock()
    }

    /// Every half minute: notice a disk that went away or came back, drop video older than the chosen number of
    /// days, and if the disk is nearly full drop the oldest video early.
    private func housekeeping() {
        if scratch { return }
        let ok = reachable(root)
        if ok != available { open(); return }
        guard ok else { return }
        let now = Date().timeIntervalSince1970
        let keepFrom = Int32((now - days * 86_400) / Recorder.chunkLen)
        tl.lock(); let all = tracks; tl.unlock()
        for (id, t) in all {
            t.lock.lock()
            for c in t.chunks where c < keepFrom && c != t.chunk { remove(id, t, c) }
            t.lock.unlock()
        }
        let p = place
        var free = p.freeBytes
        let floor = Recorder.reserve(total: p.totalBytes)
        var early = 0
        while free < floor {
            // the oldest piece of all goes first, whichever camera it belongs to
            var oldest: (String, Track, Int32)?
            for (id, t) in all {
                t.lock.lock()
                if let c = t.chunks.first, c != t.chunk, c < (oldest?.2 ?? Int32.max) { oldest = (id, t, c) }
                t.lock.unlock()
            }
            guard let o = oldest else { break }
            let size = Recorder.size(url(o.0, o.2))
            o.1.lock.lock(); remove(o.0, o.1, o.2); o.1.lock.unlock()
            free += size
            early += 1
        }
        let short = early > 0 || free < floor
        setState(available: true, notice: short ? "The recording disk is nearly full, so Homestead is keeping fewer days than you asked for. Choose a larger disk or fewer days in Settings." : "")
    }

    /// Deletes everything recorded so far. Recording carries on from each camera's next complete picture.
    func wipe() {
        tl.lock(); let all = tracks; tl.unlock()
        for (id, t) in all {
            t.lock.lock()
            try? t.fh?.close(); try? t.ix?.close()
            t.fh = nil; t.ix = nil; t.chunk = -1; t.current = []; t.cache = []
            for c in t.chunks { try? FileManager.default.removeItem(at: url(id, c)); try? FileManager.default.removeItem(at: idxURL(id, c)) }
            t.chunks = []
            t.lock.unlock()
        }
        tl.lock(); total = 0; tl.unlock()
    }
}
