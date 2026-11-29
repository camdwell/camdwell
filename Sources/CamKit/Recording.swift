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

    private final class Track {
        let lock = NSLock()
        var params = [(RTSPClient.Codec, [Data])]()
        var chunks = [Int32]()                    // every chunk on disk, ascending
        var chunk: Int32 = -1                     // the one being written
        var current = [Frame]()
        var fh: FileHandle?
        var ix: FileHandle?
        var ah: FileHandle?                       // the sound recorded beside this chunk, if the camera sends any
        var off: UInt32 = 0
        var cache = [(Int32, [Frame])]()          // a few recently read chunks, newest first
        var written: Int64 = 0                    // bytes since launch, for the space estimate
        var since = 0.0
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
    private var root: URL
    private var tracks = [String: Track]()
    private var latest = [String: (RTSPClient.Codec, [Data])]()      // what each camera is sending now, whatever folder is open
    private let tl = NSLock()
    private var total: Int64 = 0
    private var lockFD: Int32 = -1
    private let work = DispatchQueue(label: "recorder.housekeeping", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var scratch = false               // a second copy of the app (tests) records into a throw-away folder

    /// False while the chosen disk is not connected: nothing is recorded then.
    public private(set) var available = true
    /// A sentence for the user when something about the recording needs their attention; empty otherwise.
    public private(set) var notice = ""
    /// Told whenever `available` or `notice` changes (on whichever thread noticed).
    public var onState: ((Bool, String) -> Void)?
    /// How many days to keep, asked for whenever old video is cleared out.
    public var days: () -> Double
    /// The folder asked for (while a second copy of the program records elsewhere, this is still what is shown).
    private var wanted: URL
    /// True when this folder has been recorded to before: its marker file must then be there, or the disk is not connected.
    private var expectMarker: Bool

    public var bytesOnDisk: Int64 { tl.lock(); defer { tl.unlock() }; return total }

    /// `usedBefore` says this folder has held the recording before (see `markerFound`): a folder on a disk that is not
    /// connected must not be quietly re-created on the machine's own disk.
    public init(folder: URL, usedBefore: Bool, days: @escaping () -> Double) {
        root = folder
        wanted = folder
        expectMarker = usedBefore
        self.days = days
        openRoot()
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now() + 20, repeating: 30)
        t.setEventHandler { [weak self] in self?.housekeeping() }
        t.resume()
        timer = t
    }

    // MARK: where

    private func marker(_ u: URL) -> URL { u.appendingPathComponent(".camdwell-recordings") }
    /// True once the folder holds its marker file: the caller should remember that, and say so next time (`usedBefore`).
    public var markerFound: Bool { FileManager.default.fileExists(atPath: marker(wanted).path) }

    /// Whether the folder can be used right now. A folder on a drive that is not plugged in (or a share that is not
    /// connected) must not be created on the machine's own disk under the same path: on macOS such folders live under
    /// /Volumes/<disk>, and everywhere a folder that was used before must still hold its marker file.
    private func reachable(_ u: URL) -> Bool {
        let fm = FileManager.default
        let parts = u.standardizedFileURL.pathComponents
        if parts.count > 2, parts[1] == "Volumes" {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: "/Volumes/" + parts[2], isDirectory: &isDir), isDir.boolValue else { return false }
        }
        if expectMarker, u == wanted, !fm.fileExists(atPath: marker(u).path) { return false }
        guard (try? fm.createDirectory(at: u, withIntermediateDirectories: true)) != nil, fm.isWritableFile(atPath: u.path) else { return false }
        if u == wanted, !fm.fileExists(atPath: marker(u).path) { fm.createFile(atPath: marker(u).path, contents: Data("Camdwell keeps its recording in this folder.\n".utf8)) }
        return true
    }

    private func openRoot() {
        tl.lock()
        for t in tracks.values { t.lock.lock(); try? t.fh?.close(); try? t.ix?.close(); try? t.ah?.close(); t.fh = nil; t.ix = nil; t.ah = nil; t.lock.unlock() }
        tracks = [:]; total = 0
        tl.unlock()
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
        let ok = reachable(root)
        if ok {
            let fd = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
            if fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 { lockFD = fd; scratch = false; scan() }
            else {
                if fd >= 0 { close(fd) }
                scratch = true
                root = FileManager.default.temporaryDirectory.appendingPathComponent("camdwell-rec-\(getpid())", isDirectory: true)
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            }
        }
        setState(available: ok || scratch, notice: ok || scratch ? "" : "The disk chosen for recordings is not connected, so nothing is being recorded. Connect it, or choose another place in Settings.")
        // Cameras only announce their video settings when they connect or change them. A folder that has just been
        // opened (a new place, or a disk that came back) must be told what each camera is sending, or nothing of
        // theirs could be recorded until they next reconnected.
        tl.lock(); let known = latest; tl.unlock()
        for (id, p) in known { params(id, p.0, p.1) }
    }

    private func setState(available a: Bool, notice n: String) {
        guard a != available || n != notice else { return }
        available = a; notice = n
        onState?(a, n)
    }

    /// Finds what is already recorded: only file names and sizes are read here, never the video or its indexes.
    private func scan() {
        let fm = FileManager.default
        var sum: Int64 = 0
        var found = [String: Track]()
        for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let t = Track()
            if let d = try? Data(contentsOf: dir.appendingPathComponent("params.par")) { t.params = Recording.decodeParams(d) }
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
    public func use(folder: URL) {
        work.async {
            self.root = folder
            self.wanted = folder
            self.expectMarker = false               // the user has just pointed at it: it may be made
            self.openRoot()
        }
    }

    public var place: Place {
        let shown = wanted
        let fm = FileManager.default
        var probe = shown
        while !fm.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe = probe.deletingLastPathComponent() }
        let fs = try? fm.attributesOfFileSystem(forPath: probe.path)
        var free = (fs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        let size = (fs?[.systemSize] as? NSNumber)?.int64Value ?? 0
        var name = "This machine", network = false
        #if canImport(Darwin)
        let v = try? probe.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityForImportantUsageKey, .volumeIsLocalKey])
        if let n = v?.volumeName { name = n }
        if let f = v?.volumeAvailableCapacityForImportantUsage, f > 0 { free = f }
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

    private func dir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    public func url(_ id: String, _ chunk: Int32) -> URL { dir(id).appendingPathComponent("\(chunk).bin") }
    private func idxURL(_ id: String, _ chunk: Int32) -> URL { dir(id).appendingPathComponent("\(chunk).idx") }
    private func audURL(_ id: String, _ chunk: Int32) -> URL { dir(id).appendingPathComponent("\(chunk).aud") }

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

    public func params(_ id: String, _ codec: RTSPClient.Codec, _ sets: [Data]) {
        tl.lock(); latest[id] = (codec, sets); tl.unlock()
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
            try? h.write(contentsOf: Recording.encodeParams(codec, sets))
            try? h.close()
        }
    }

    public func append(_ id: String, _ nals: [Data], key: Bool) {
        guard available else { return }
        let t = track(id)
        let now = Date().timeIntervalSince1970
        t.lock.lock(); defer { t.lock.unlock() }
        guard !t.params.isEmpty else { return }
        let ch = Int32(now / Recording.chunkLen)
        if t.fh == nil || (ch != t.chunk && key) {
            guard key else { return }                                   // every piece starts with a complete picture
            try? t.fh?.close(); try? t.ix?.close(); try? t.ah?.close(); t.ah = nil
            if t.chunk >= 0, !t.current.isEmpty { t.cache.insert((t.chunk, t.current), at: 0); if t.cache.count > 4 { t.cache.removeLast() } }
            try? FileManager.default.createDirectory(at: dir(id), withIntermediateDirectories: true)
            let u = url(id, ch), iu = idxURL(id, ch)
            // after a restart inside the same ten minutes the piece is already there: carry on at its end
            let resumed = FileManager.default.fileExists(atPath: iu.path) ? Recording.readIndex(iu, chunk: ch, binSize: Recording.size(u)) : []
            if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
            if !FileManager.default.fileExists(atPath: iu.path) { FileManager.default.createFile(atPath: iu.path, contents: nil) }
            t.fh = try? FileHandle(forWritingTo: u)
            t.ix = try? FileHandle(forWritingTo: iu)
            var end: UInt64 = 0
            if let h = t.fh { end = (try? h.seekToEnd()) ?? 0 }
            // an index cut short by a crash is trimmed back to the frames that are really there
            if let h = t.ix { try? h.truncate(atOffset: UInt64(resumed.count * Recording.recLen)); _ = try? h.seekToEnd() }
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
            try? fh.close(); try? t.ix?.close(); try? t.ah?.close(); t.fh = nil; t.ix = nil; t.ah = nil
            return
        }
        var rec = Data(capacity: Recording.recLen)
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

    // MARK: sound

    /// One packet of recorded sound.
    public struct Sound {
        public let t: Double
        public let format: AudioFormat
        public let data: Data
    }

    private static let soundHead = 16         // time 8, kind 1, channels 1, rate 4, size 2

    /// Sound is kept beside the picture, in a file of its own per chunk, exactly as the camera sent it.
    public func appendAudio(_ id: String, _ f: AudioFormat, _ payload: Data) {
        guard available, !payload.isEmpty, payload.count < 65536 else { return }
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        guard t.fh != nil, t.chunk >= 0 else { return }                 // sound is only kept while the picture is
        if t.ah == nil {
            let u = audURL(id, t.chunk)
            if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
            t.ah = try? FileHandle(forWritingTo: u)
            _ = try? t.ah?.seekToEnd()
        }
        guard let h = t.ah else { return }
        var rec = Data(capacity: Recording.soundHead + payload.count)
        var tt = Date().timeIntervalSince1970, rate = UInt32(f.rate), size = UInt16(payload.count)
        withUnsafeBytes(of: &tt) { rec.append(contentsOf: $0) }
        rec.append(f.kind.rawValue); rec.append(UInt8(min(f.channels, 255)))
        withUnsafeBytes(of: &rate) { rec.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { rec.append(contentsOf: $0) }
        rec.append(payload)
        do { try h.write(contentsOf: rec) } catch { try? h.close(); t.ah = nil; return }
        t.written += Int64(rec.count)
        tl.lock(); total += Int64(rec.count); tl.unlock()
    }

    /// Reads recorded sound forwards from a moment, a little at a time, for playing back beside the picture.
    public final class SoundReader {
        private let rec: Recording
        private let id: String
        private var chunk: Int32
        private var data = [UInt8]()
        private var pos = 0
        private var loaded: Int32 = -1
        private var fileRead: UInt64 = 0          // how much of the chunk's file has been read so far

        init(_ rec: Recording, _ id: String, from t: Double) {
            self.rec = rec; self.id = id
            chunk = Int32(t / Recording.chunkLen)
            _ = next(until: t)                                           // skip what came before
        }

        /// Everything recorded before `time` that has not been handed out yet.
        public func next(until time: Double) -> [Sound] {
            var out = [Sound]()
            while true {
                if loaded != chunk {
                    data = [UInt8]((try? Data(contentsOf: rec.audURL(id, chunk))) ?? Data())
                    pos = 0; loaded = chunk; fileRead = UInt64(data.count)
                } else if chunk >= Int32(Date().timeIntervalSince1970 / Recording.chunkLen) - 1 {
                    // a chunk that may still be growing: read only what has been added since last time
                    if let h = try? FileHandle(forReadingFrom: rec.audURL(id, chunk)) {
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
                guard Double(chunk + 1) * Recording.chunkLen <= time else { return out }
                chunk += 1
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

    /// The frames of one piece. Call with the track's lock held.
    private func frames(_ t: Track, _ id: String, _ chunk: Int32) -> [Frame] {
        if chunk == t.chunk { return t.current }
        if let k = t.cache.firstIndex(where: { $0.0 == chunk }) {
            let hit = t.cache.remove(at: k)
            t.cache.insert(hit, at: 0)
            return hit.1
        }
        guard t.chunks.contains(chunk) else { return [] }
        let f = Recording.readIndex(idxURL(id, chunk), chunk: chunk, binSize: Recording.size(url(id, chunk)))
        t.cache.insert((chunk, f), at: 0)
        if t.cache.count > 4 { t.cache.removeLast() }
        return f
    }

    /// The last complete picture recorded at or before `time`, looking back at most twenty minutes.
    public func keyframe(_ id: String, atOrBefore time: Double) -> Frame? {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        var c = Int32(time / Recording.chunkLen)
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
    public func next(_ id: String, after f: Frame) -> Frame? {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        let cur = frames(t, id, f.chunk)
        if Int(f.i) + 1 < cur.count { return cur[Int(f.i) + 1] }
        guard let n = t.chunks.first(where: { $0 > f.chunk }) else { return nil }
        return frames(t, id, n).first
    }

    /// The parts of a stored frame, read back from disk. nil when its piece has been cleared out meanwhile.
    public func read(_ id: String, _ f: Frame) -> [Data]? {
        guard let fh = try? FileHandle(forReadingFrom: url(id, f.chunk)) else { return nil }
        defer { try? fh.close() }
        guard (try? fh.seek(toOffset: UInt64(f.off))) != nil, let d = try? fh.read(upToCount: Int(f.size)), d.count == Int(f.size) else { return nil }
        return Recording.split(d)
    }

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
    public func latestKeyframe(_ id: String) -> Frame? { keyframe(id, atOrBefore: Date().timeIntervalSince1970 + 1) }

    public func paramSet(_ id: String, _ pv: Int16) -> (RTSPClient.Codec, [Data])? {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        return Int(pv) < t.params.count && pv >= 0 ? t.params[Int(pv)] : nil
    }

    /// Roughly the earliest recorded moment (the start of the oldest piece on disk).
    public func start() -> Double {
        tl.lock(); let all = Array(tracks.values); tl.unlock()
        var s = Date().timeIntervalSince1970
        for t in all { t.lock.lock(); if let c = t.chunks.first { s = min(s, Double(c) * Recording.chunkLen) }; t.lock.unlock() }
        return s
    }

    // MARK: space

    /// How much one day of recording takes, from what the cameras have actually been sending since launch.
    /// nil until there has been a minute to measure.
    public func bytesPerDay() -> Int64? {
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

    /// Free space Camdwell never eats into: recorders that fill a disk to the last byte break it for everything else.
    /// 5 GB or a twentieth of the disk, whichever is more; on a small disk, where 5 GB would be most or all of it, a quarter.
    public static func reserve(total: Int64) -> Int64 { max(min(5_000_000_000, total / 4), total / 20) }

    private func remove(_ id: String, _ t: Track, _ chunk: Int32) {
        let freed = Recording.size(url(id, chunk)) + Recording.size(audURL(id, chunk))
        try? FileManager.default.removeItem(at: url(id, chunk))
        try? FileManager.default.removeItem(at: idxURL(id, chunk))
        try? FileManager.default.removeItem(at: audURL(id, chunk))
        t.chunks.removeAll { $0 == chunk }
        t.cache.removeAll { $0.0 == chunk }
        tl.lock(); total -= freed; tl.unlock()
    }

    /// Every half minute: notice a disk that went away or came back, drop video older than the chosen number of
    /// days, and if the disk is nearly full drop the oldest video early.
    private func housekeeping() {
        if scratch { return }
        let ok = reachable(root)
        if ok != (available && !scratch) { openRoot(); return }
        guard ok else { return }
        let now = Date().timeIntervalSince1970
        let keepFrom = Int32((now - max(days(), 0.04) * 86_400) / Recording.chunkLen)
        tl.lock(); let all = tracks; tl.unlock()
        for (id, t) in all {
            t.lock.lock()
            for c in t.chunks where c < keepFrom && c != t.chunk { remove(id, t, c) }
            t.lock.unlock()
        }
        let p = place
        var free = p.freeBytes
        let floor = Recording.reserve(total: p.totalBytes)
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
            let size = Recording.size(url(o.0, o.2))
            o.1.lock.lock(); remove(o.0, o.1, o.2); o.1.lock.unlock()
            free += size
            early += 1
        }
        let short = early > 0 || free < floor
        setState(available: true, notice: short ? "The recording disk is nearly full, so Camdwell is keeping fewer days than you asked for. Choose a larger disk or fewer days in Settings." : "")
    }

    /// Deletes everything recorded so far. Recording carries on from each camera's next complete picture.
    public func wipe() {
        tl.lock(); let all = tracks; tl.unlock()
        for (id, t) in all {
            t.lock.lock()
            try? t.fh?.close(); try? t.ix?.close(); try? t.ah?.close()
            t.fh = nil; t.ix = nil; t.ah = nil; t.chunk = -1; t.current = []; t.cache = []
            for c in t.chunks { try? FileManager.default.removeItem(at: url(id, c)); try? FileManager.default.removeItem(at: idxURL(id, c)); try? FileManager.default.removeItem(at: audURL(id, c)) }
            t.chunks = []
            t.lock.unlock()
        }
        tl.lock(); total = 0; tl.unlock()
    }
}
