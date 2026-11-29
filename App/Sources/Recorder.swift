import Foundation
import CamKit

/// Rolling on-disk recording of every camera's compressed stream, so all cameras can be scrubbed in sync.
/// Lives in the Caches folder and keeps the last `retention` seconds, across restarts of the app: every chunk of
/// compressed video has an index file beside it, read back at launch. A second copy of the app running at the
/// same time (the self-test) records into a folder of its own and leaves this one alone.
final class Recorder {
    static let shared = Recorder()

    struct Entry { let t: Double; let chunk: Int32; let off: UInt32; let size: UInt32; let key: Bool; let pv: Int16 }

    private final class Track {
        let lock = NSLock()
        var entries = [Entry]()
        var base = 0                                  // absolute index of entries[0]
        var params = [(RTSPClient.Codec, [Data])]()
        var chunk: Int32 = -1
        var fh: FileHandle?
        var ix: FileHandle?                           // the chunk's index: one fixed-size record per frame
        var off: UInt32 = 0
    }

    let dir: URL
    private var lockFD: Int32 = -1
    private static let recLen = 19                    // time 8, offset 4, size 4, key 1, parameter set 2
    /// How far back the recording reaches. Every frame's place on disk is held in memory, which is what limits this for now.
    let retention = 4 * 3600.0
    /// Hard ceiling on disk use. When the recording passes it, the oldest ten minutes are dropped early.
    let capBytes: Int64 = Int64((Recorder.arg("--rec-cap-mb") ?? Double(max(UserDefaults.standard.integer(forKey: "recCapGB"), 1)) * 1000) * 1_000_000)
    private var totalBytes: Int64 = 0
    private var floorChunk: Int32 = 0
    private var raisedAt: Int32 = 0
    private var firstChunk: Int32 = 0
    private(set) var trims = 0
    /// Test overrides: `--rec-cap-mb N` and `--rec-chunk seconds`.
    static func arg(_ name: String) -> Double? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return Double(a[i + 1])
    }
    var bytesOnDisk: Int64 { tl.lock(); defer { tl.unlock() }; return totalBytes }
    private let chunkLen = Recorder.arg("--rec-chunk") ?? 600.0
    private var tracks = [String: Track]()
    private let tl = NSLock()
    let started = Date().timeIntervalSince1970

    private init() {
        let fm = FileManager.default
        let root = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Homestead Cameras")
        let main = root.appendingPathComponent("rec")
        try? fm.createDirectory(at: main, withIntermediateDirectories: true)
        let fd = open(main.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        let primary = fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0
        let testing = Recorder.arg("--rec-chunk") != nil || Recorder.arg("--rec-cap-mb") != nil
        if primary && !testing {
            dir = main
            lockFD = fd
            for n in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where n.hasPrefix("rec-") {      // left by earlier second copies
                try? fm.removeItem(at: root.appendingPathComponent(n))
            }
            let meta = main.appendingPathComponent("meta"), want = "2 \(chunkLen)"
            if (try? String(contentsOf: meta, encoding: .utf8)) == want { loadExisting() }
            else {
                for n in (try? fm.contentsOfDirectory(atPath: main.path)) ?? [] where n != ".lock" { try? fm.removeItem(at: main.appendingPathComponent(n)) }
                try? want.write(to: meta, atomically: true, encoding: .utf8)
            }
        } else {
            if fd >= 0 { close(fd) }
            dir = root.appendingPathComponent("rec-\(getpid())")
            try? fm.removeItem(at: dir)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private func idxURL(_ id: String, _ chunk: Int32) -> URL { dir.appendingPathComponent("\(id)-\(chunk).idx") }
    private func parURL(_ id: String) -> URL { dir.appendingPathComponent(id + ".par") }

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

    /// Reads back what an earlier run recorded, so the timeline still reaches back after a restart.
    private func loadExisting() {
        let fm = FileManager.default
        let now = Date().timeIntervalSince1970
        let keep = Int32((now - retention) / chunkLen)
        var chunks = [String: [Int32]]()
        for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasSuffix(".idx") || n.hasSuffix(".bin") {
            let stem = String(n.dropLast(4))
            guard let dash = stem.lastIndex(of: "-"), let c = Int32(stem[stem.index(after: dash)...]) else { continue }
            if c < keep { try? fm.removeItem(at: dir.appendingPathComponent(n)); continue }
            if n.hasSuffix(".idx") { chunks[String(stem[..<dash]), default: []].append(c) }
        }
        var total: Int64 = 0, frames = 0
        var first = Int32.max
        for (id, cs) in chunks {
            let t = Track()
            if let d = try? Data(contentsOf: parURL(id)) { t.params = Recorder.decodeParams(d) }
            guard !t.params.isEmpty else { continue }
            for c in cs.sorted() {
                guard let d = try? Data(contentsOf: idxURL(id, c)) else { continue }
                let size = ((try? fm.attributesOfItem(atPath: url(id, c).path))?[.size] as? NSNumber)?.int64Value ?? 0
                d.withUnsafeBytes { raw in
                    var o = 0
                    while o + Recorder.recLen <= raw.count {
                        let tt = raw.loadUnaligned(fromByteOffset: o, as: Double.self)
                        let off = raw.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self)
                        let sz = raw.loadUnaligned(fromByteOffset: o + 12, as: UInt32.self)
                        let key = raw[o + 16] != 0
                        let pv = raw.loadUnaligned(fromByteOffset: o + 17, as: Int16.self)
                        o += Recorder.recLen
                        // anything that does not add up (a write cut short by a crash) ends this chunk
                        guard Int64(off) + Int64(sz) <= size, pv >= 0, Int(pv) < t.params.count, tt <= now + 5,
                              tt >= (t.entries.last?.t ?? 0) else { break }
                        t.entries.append(Entry(t: tt, chunk: c, off: off, size: sz, key: key, pv: pv))
                        total += Int64(sz)
                    }
                }
                first = min(first, c)
            }
            if !t.entries.isEmpty { tracks[id] = t; frames += t.entries.count }
        }
        totalBytes = total
        if first != Int32.max { firstChunk = first }
        print(String(format: "rec: kept %.2f GB from earlier runs (%d cameras, %d frames)", Double(total) / 1e9, tracks.count, frames)); fflush(stdout)
    }

    private func track(_ id: String) -> Track {
        tl.lock(); defer { tl.unlock() }
        if let t = tracks[id] { return t }
        let t = Track(); tracks[id] = t; return t
    }

    func url(_ id: String, _ chunk: Int32) -> URL { dir.appendingPathComponent("\(id)-\(chunk).bin") }

    func params(_ id: String, _ codec: RTSPClient.Codec, _ sets: [Data]) {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        if let l = t.params.last, l.0 == codec, l.1 == sets { return }       // a reconnect usually brings the same sets again
        t.params.append((codec, sets))
        let u = parURL(id)
        if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
        if let h = try? FileHandle(forWritingTo: u) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Recorder.encodeParams(codec, sets))
            try? h.close()
        }
    }

    func append(_ id: String, _ nals: [Data], key: Bool) {
        let t = track(id)
        let now = Date().timeIntervalSince1970
        t.lock.lock(); defer { t.lock.unlock() }
        guard !t.params.isEmpty else { return }
        let ch = Int32(now / chunkLen)
        if t.fh == nil || (ch != t.chunk && key) {
            guard key else { return }
            try? t.fh?.close(); try? t.ix?.close()
            let u = url(id, ch), iu = idxURL(id, ch)
            // after a restart inside the same ten minutes the chunk is already there: carry on at its end
            if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
            if !FileManager.default.fileExists(atPath: iu.path) { FileManager.default.createFile(atPath: iu.path, contents: nil) }
            t.fh = try? FileHandle(forWritingTo: u)
            t.ix = try? FileHandle(forWritingTo: iu)
            var end: UInt64 = 0
            if let h = t.fh { end = (try? h.seekToEnd()) ?? 0 }
            if let h = t.ix { _ = try? h.seekToEnd() }
            t.chunk = ch
            t.off = UInt32(truncatingIfNeeded: end)
            // drop whole chunks that fell out of the retention window
            tl.lock()
            let keep = Int32((now - retention) / chunkLen)
            if firstChunk == 0 { firstChunk = ch }
            if raisedAt != ch {                                   // once per chunk: make room for the chunk now starting
                raisedAt = ch
                let held = max(floorChunk, keep, firstChunk)      // oldest chunk still on disk
                let per = max(1, totalBytes / Int64(max(1, ch - held)))
                if totalBytes + per > capBytes {                  // every camera gives up its oldest chunks
                    let d = Int32((totalBytes + per - capBytes + per - 1) / per)
                    floorChunk = min(ch, held + d)
                    trims += 1
                    print(String(format: "rec trim: %.2f GB held in %d chunks, dropping %d (cap %.2f GB)",
                                 Double(totalBytes) / 1e9, Int(ch - held), Int(floorChunk - held), Double(capBytes) / 1e9))
                }
            }
            let oldest = max(keep, floorChunk)
            tl.unlock()
            var drop = 0
            var gone = Set<Int32>()
            var freed: Int64 = 0
            while drop < t.entries.count, t.entries[drop].chunk < oldest { gone.insert(t.entries[drop].chunk); freed += Int64(t.entries[drop].size); drop += 1 }
            if drop > 0 { t.entries.removeFirst(drop); t.base += drop; tl.lock(); totalBytes -= freed; tl.unlock() }
            for c in gone { try? FileManager.default.removeItem(at: url(id, c)); try? FileManager.default.removeItem(at: idxURL(id, c)) }
        }
        guard let fh = t.fh else { return }
        var buf = Data()
        for n in nals {
            var be = UInt32(n.count).bigEndian
            withUnsafeBytes(of: &be) { buf.append(contentsOf: $0) }
            buf.append(n)
        }
        // a full disk must stop the recording, not the app
        do { try fh.write(contentsOf: buf) } catch { try? fh.close(); try? t.ix?.close(); t.fh = nil; t.ix = nil; return }
        var rec = Data(capacity: Recorder.recLen)
        var tt = now, ro = t.off, rs = UInt32(buf.count), rk: UInt8 = key ? 1 : 0, rp = Int16(t.params.count - 1)
        withUnsafeBytes(of: &tt) { rec.append(contentsOf: $0) }
        withUnsafeBytes(of: &ro) { rec.append(contentsOf: $0) }
        withUnsafeBytes(of: &rs) { rec.append(contentsOf: $0) }
        rec.append(rk)
        withUnsafeBytes(of: &rp) { rec.append(contentsOf: $0) }
        try? t.ix?.write(contentsOf: rec)
        t.entries.append(Entry(t: now, chunk: t.chunk, off: t.off, size: UInt32(buf.count), key: key, pv: Int16(t.params.count - 1)))
        t.off += UInt32(buf.count)
        tl.lock(); totalBytes += Int64(buf.count); tl.unlock()
    }

    /// Deletes everything recorded so far. Recording carries on from the next keyframe.
    func wipe() {
        tl.lock(); let all = Array(tracks.values); tl.unlock()
        for t in all {
            t.lock.lock()
            try? t.fh?.close(); try? t.ix?.close()
            t.fh = nil; t.ix = nil
            t.base += t.entries.count
            t.entries = []
            t.lock.unlock()
        }
        for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasSuffix(".bin") || n.hasSuffix(".idx") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(n))
        }
        tl.lock(); totalBytes = 0; tl.unlock()
    }

    func entry(_ id: String, _ i: Int) -> Entry? {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        let k = i - t.base
        return k >= 0 && k < t.entries.count ? t.entries[k] : nil
    }

    func paramSet(_ id: String, _ pv: Int16) -> (RTSPClient.Codec, [Data])? {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        return Int(pv) < t.params.count && pv >= 0 ? t.params[Int(pv)] : nil
    }

    /// Absolute index of the last keyframe at or before `time`.
    func keyBefore(_ id: String, _ time: Double) -> Int? {
        let t = track(id)
        t.lock.lock(); defer { t.lock.unlock() }
        var lo = 0, hi = t.entries.count
        while lo < hi { let m = (lo + hi) / 2; if t.entries[m].t <= time { lo = m + 1 } else { hi = m } }
        var i = lo - 1
        while i >= 0 { if t.entries[i].key { return i + t.base }; i -= 1 }
        return nil
    }

    /// Earliest recorded moment across all cameras.
    func start() -> Double {
        tl.lock(); let all = Array(tracks.values); tl.unlock()
        var s = Date().timeIntervalSince1970
        for t in all { t.lock.lock(); if let f = t.entries.first { s = min(s, f.t) }; t.lock.unlock() }
        return s
    }

    func diskBytes() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

