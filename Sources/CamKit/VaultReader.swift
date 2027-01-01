import Foundation

/// A place in recorded footage, wherever it is kept: the picture in hand and a way on to the next.
public protocol FootageCursor: AnyObject {
    var codec: RTSPClient.Codec { get }
    var sets: [Data] { get }
    var t: Double { get }
    var key: Bool { get }
    func read() -> [Data]?
    func advance() -> Bool
}
extension ArchiveCursor: FootageCursor {}

/// A place in one camera's full-quality recording, moved forward a picture at a time.
///
/// It reads the files the vault writes (`Vault`): a header, then pieces, each a complete picture and what follows
/// it. One file is held open and read in order; nothing is opened again per picture. The files sit on a disk or a
/// share that others can reach, so nothing in them is trusted: every size is checked against the file before it is
/// believed, and a file that is cut short, or is not one of ours, simply ends.
public final class VaultCursor: FootageCursor {
    public private(set) var codec: RTSPClient.Codec
    public private(set) var sets: [Data]
    /// When the picture in hand was taken (seconds since 1970, by the recording machine's clock).
    public private(set) var t: Double
    public private(set) var key: Bool
    /// How far the recording was found to run towards the moment asked for: the end of the last run of pictures
    /// that begins at or before it. A camera that sends a complete picture only now and then is still covered
    /// long after that picture.
    public private(set) var reach: Double

    private var files: [Vault.File]
    private let more: () -> [Vault.File]
    private var file: Vault.File
    private var fh: FileHandle
    private var first: UInt64 = 0                 // where the pieces of the open file begin
    private var entries = [(size: Int, duration: UInt32, key: Bool)]()
    private var index = 0
    private var at: UInt64 = 0                    // where the picture in hand lies in the file
    private var following: UInt64 = 0             // where the piece after this one begins
    private var here: UInt64 = 0                  // where the piece in hand begins

    static let largestHeader = 1_000_000
    static let largestPicture = 48_000_000
    static let mostPieces = 20_000                // more than any file of ours holds; a file made to waste time ends here

    /// The picture a viewer asking for the moment `t` starts from: the complete picture at or before it. nil when
    /// nothing of the camera was recorded before `t`. `more` is asked for the list again when the end is reached,
    /// so that a viewer who catches up with the present carries on into files made since.
    public init?(files list: [Vault.File], at t: Double, more: @escaping () -> [Vault.File] = { [] }) {
        let sorted = list.sorted { $0.start < $1.start }
        // the newest file that starts at or before the moment; one that turns out to hold nothing (it is not one of
        // ours, or it was only just begun and has no pictures yet) gives way to the one before
        var i = (sorted.lastIndex { $0.start <= t }) ?? -1
        var found: (Vault.File, FileHandle, RTSPClient.Codec, [Data], UInt64, UInt64, Double)?
        var tried = 0
        while i >= 0, tried < 3, found == nil {
            if let fh = try? FileHandle(forReadingFrom: sorted[i].url) {
                if let h = VaultCursor.header(fh) {
                    // the last piece that starts on a complete picture at or before the moment
                    var offset = h.end, best: UInt64?, walked = 0, far = sorted[i].start
                    while walked < VaultCursor.mostPieces, let p = VaultCursor.piece(fh, offset, start: sorted[i].start) {
                        if p.start > t, best != nil { break }
                        if p.entries.first?.key == true { best = offset }
                        far = p.start + Double(p.entries.reduce(UInt64(0)) { $0 + UInt64($1.duration) }) / 90_000
                        if p.start > t { break }
                        offset = p.following; walked += 1
                    }
                    if let b = best { found = (sorted[i], fh, h.codec, h.sets, h.end, b, far) }
                }
                if found == nil { try? fh.close() }
            }
            if found == nil { i -= 1; tried += 1 }
        }
        guard let f = found else { return nil }
        files = sorted; self.more = more
        file = f.0; fh = f.1; codec = f.2; sets = f.3; first = f.4; reach = f.6
        self.t = f.0.start; key = false
        guard take(f.5) else { return nil }
    }

    deinit { try? fh.close() }

    /// The picture in hand, as the camera sent it. nil when the file can no longer be read.
    public func read() -> [Data]? {
        guard index < entries.count, let d = bytes(at, entries[index].size) else { return nil }
        var out = [Data]()
        var i = d.startIndex
        while i + 4 <= d.endIndex {
            let n = Int(d[i]) << 24 | Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3])
            i += 4
            guard n > 0, i + n <= d.endIndex else { return nil }
            out.append(d.subdata(in: i..<(i + n)))
            i += n
        }
        return i == d.endIndex && !out.isEmpty ? out : nil
    }

    /// Moves to the next picture. False at the end of what was recorded, and where the camera's picture settings
    /// change (whoever is watching asks again from there, and is told the new settings).
    public func advance() -> Bool {
        if index + 1 < entries.count {
            at += UInt64(entries[index].size)
            t += Double(entries[index].duration) / 90_000
            index += 1
            key = entries[index].key
            return true
        }
        if take(following) { return true }
        // the end of this file: on to the next one, if there is one. A file with no pictures in it (the server
        // stopped as it was begun) is stepped over, unless it is the newest, which may yet get some.
        var list = files
        if list.last?.url == file.url { list = more().sorted { $0.start < $1.start }; files = list }
        let after: [Vault.File]
        if let k = list.firstIndex(where: { $0.url == file.url }) { after = Array(list[(k + 1)...]) } else { after = list.filter { $0.start > file.start } }
        for next in after.prefix(3) {
            let newest = next.url == list.last?.url
            guard let nfh = try? FileHandle(forReadingFrom: next.url) else { if newest { return false }; continue }
            guard let h = VaultCursor.header(nfh) else { try? nfh.close(); if newest { return false }; continue }
            guard h.codec == codec, h.sets == sets else { try? nfh.close(); return false }
            let old = (file, fh, first)
            file = next; fh = nfh; first = h.end
            if take(first) { try? old.1.close(); return true }
            try? nfh.close()
            (file, fh, first) = old
            if newest { return false }
        }
        return false
    }

    // MARK: the file

    private func bytes(_ offset: UInt64, _ count: Int) -> Data? { VaultCursor.bytes(fh, offset, count) }

    private static func bytes(_ fh: FileHandle, _ offset: UInt64, _ count: Int) -> Data? {
        guard count >= 0, count <= VaultCursor.largestPicture, (try? fh.seek(toOffset: offset)) != nil,
              let d = try? fh.read(upToCount: count), d.count == count else { return nil }
        return d
    }

    private static func u32(_ d: Data, _ i: Int) -> Int? {
        guard i >= 0, i + 4 <= d.count else { return nil }
        let s = d.startIndex + i
        return Int(d[s]) << 24 | Int(d[s + 1]) << 16 | Int(d[s + 2]) << 8 | Int(d[s + 3])
    }

    private static func name(_ d: Data, _ i: Int) -> String? {
        guard i >= 0, i + 4 <= d.count else { return nil }
        return String(decoding: d.subdata(in: (d.startIndex + i)..<(d.startIndex + i + 4)), as: UTF8.self)
    }

    /// Reads the start of a file: which codec, the camera's settings, and where the pieces begin.
    static func header(_ fh: FileHandle) -> (codec: RTSPClient.Codec, sets: [Data], end: UInt64)? {
        guard (try? fh.seek(toOffset: 0)) != nil, let top = try? fh.read(upToCount: 8), top.count == 8,
              name(top, 4) == "ftyp", let fs = u32(top, 0), fs >= 8, fs <= 256,
              (try? fh.seek(toOffset: UInt64(fs))) != nil, let mh = try? fh.read(upToCount: 8), mh.count == 8,
              name(mh, 4) == "moov", let ms = u32(mh, 0), ms >= 16, ms <= largestHeader,
              let moov = try? fh.read(upToCount: ms - 8), moov.count == ms - 8 else { return nil }
        let b = [UInt8](moov)
        func find(_ s: String) -> Int? {
            let want = Array(s.utf8)
            guard b.count >= 4 else { return nil }
            for i in 0...(b.count - 4) where b[i] == want[0] && b[i + 1] == want[1] && b[i + 2] == want[2] && b[i + 3] == want[3] { return i + 4 }
            return nil
        }
        func set(_ i: inout Int) -> Data? {
            guard i + 2 <= b.count else { return nil }
            let n = Int(b[i]) << 8 | Int(b[i + 1]); i += 2
            guard n > 0, i + n <= b.count else { return nil }
            defer { i += n }
            return Data(b[i..<(i + n)])
        }
        let end = UInt64(fs + ms)
        if var i = find("avcC") {
            i += 6                                                   // version, profile, compatibility, level, sizes, one SPS
            guard let sps = set(&i), i < b.count else { return nil }
            i += 1                                                   // one PPS
            guard let pps = set(&i) else { return nil }
            return (.h264, [sps, pps], end)
        }
        if var i = find("hvcC") {
            i += 23                                                  // the profile fields, as `FMP4` writes them
            var sets = [Data]()
            for _ in 0..<3 {
                i += 3                                               // the kind, and "one of them"
                guard let s = set(&i) else { return nil }
                sets.append(s)
            }
            return (.h265, sets, end)
        }
        return nil
    }

    private struct Piece {
        var start: Double
        var entries: [(size: Int, duration: UInt32, key: Bool)]
        var data: UInt64
        var following: UInt64
    }

    /// Reads the piece that begins at `offset`: its pictures' sizes and where they lie. nil at the end of the file,
    /// at a piece that was cut short, and at anything that is not a piece.
    private func piece(_ offset: UInt64) -> Piece? { VaultCursor.piece(fh, offset, start: file.start) }

    private static func piece(_ fh: FileHandle, _ offset: UInt64, start: Double) -> Piece? {
        // one read fetches the whole of an ordinary piece's list (a share is asked once per piece, not three times)
        guard let size = try? fh.seekToEnd(), offset + 16 <= size, (try? fh.seek(toOffset: offset)) != nil,
              var block = try? fh.read(upToCount: 4096), block.count >= 16,
              VaultCursor.name(block, 4) == "moof", let n = VaultCursor.u32(block, 0), n >= 16, n <= VaultCursor.largestHeader,
              offset + UInt64(n) + 8 <= size else { return nil }
        if block.count < n + 8 { guard let whole = bytes(fh, offset, n + 8) else { return nil }; block = whole }
        let moof = block.subdata(in: (block.startIndex + 8)..<(block.startIndex + n))
        let mh = block.subdata(in: (block.startIndex + n)..<(block.startIndex + n + 8))
        guard VaultCursor.name(mh, 4) == "mdat", let mn = VaultCursor.u32(mh, 0), mn >= 8,
              offset + UInt64(n) + UInt64(mn) <= size else { return nil }
        let following = offset + UInt64(n) + UInt64(mn)
        // the boxes inside: the picture track's is the one numbered 1
        var i = 0
        while let bs = VaultCursor.u32(moof, i), let bn = VaultCursor.name(moof, i + 4), bs >= 8, i + bs <= moof.count {
            defer { i += bs }
            guard bn == "traf" else { continue }
            var j = i + 8, track = 0, time: UInt64 = 0
            var entries = [(size: Int, duration: UInt32, key: Bool)]()
            var data: UInt64 = 0
            while let cs = VaultCursor.u32(moof, j), let cn = VaultCursor.name(moof, j + 4), cs >= 8, j + cs <= i + bs {
                defer { j += cs }
                if cn == "tfhd" { track = VaultCursor.u32(moof, j + 12) ?? 0 }
                if cn == "tfdt", let hi = VaultCursor.u32(moof, j + 12), let lo = VaultCursor.u32(moof, j + 16) { time = UInt64(hi) << 32 | UInt64(lo) }
                if cn == "trun", track == 1 {
                    // as `FMP4.recordingFragment` writes it: where the data is, then length, size and kind of each picture
                    guard let flags = VaultCursor.u32(moof, j + 8), flags & 0xffffff == 0x000701, let count = VaultCursor.u32(moof, j + 12),
                          let off = VaultCursor.u32(moof, j + 16), count > 0, count <= 100_000, 20 + count * 12 <= cs else { return nil }
                    var total = 0
                    for k in 0..<count {
                        let e = j + 20 + k * 12
                        guard let d = VaultCursor.u32(moof, e), let s = VaultCursor.u32(moof, e + 4), let f = VaultCursor.u32(moof, e + 8),
                              s > 4, s <= VaultCursor.largestPicture else { return nil }
                        entries.append((s, UInt32(d), f & 0x0001_0000 == 0))
                        total += s
                    }
                    guard off >= n + 8, UInt64(off) + UInt64(total) <= UInt64(n) + UInt64(mn) else { return nil }
                    data = offset + UInt64(off)
                }
            }
            if track == 1, !entries.isEmpty {
                return Piece(start: start + Double(time) / 90_000, entries: entries, data: data, following: following)
            }
        }
        return nil
    }

    /// Makes the first picture of the piece at `offset` the one in hand.
    private func take(_ offset: UInt64) -> Bool {
        guard let p = piece(offset) else { return false }
        entries = p.entries; index = 0; at = p.data; following = p.following; here = offset
        t = p.start; key = p.entries[0].key
        return true
    }
}

// MARK: whole pieces, for a clip to keep

extension VaultCursor {
    static let largestPiece = 96_000_000

    /// Only for Camdwell's fragmented MP4 exports. The caller cleans up the temporary download.
    public static func saveExport(_ file: URL, mime: String?, to destination: URL) throws {
        guard mime?.lowercased() == "video/mp4" else { throw ExportError.notVideo }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard let h = header(handle), h.end < size else { throw ExportError.incomplete }
        // Walk fragment headers, skipping the media payload. Reject even a partial final fragment.
        var offset = h.end
        while offset < size {
            guard let p = piece(handle, offset, start: 0), p.following <= size,
                  offset != h.end || p.entries.first?.key == true else { throw ExportError.incomplete }
            offset = p.following
        }
        try installExport(file, to: destination)
    }

    private enum ExportError: LocalizedError {
        case notVideo, incomplete
        var errorDescription: String? {
            switch self {
            case .notVideo: return "The server did not send an MP4 video. Check your sign-in and try again."
            case .incomplete: return "The downloaded clip is incomplete or invalid. Try again."
            }
        }
    }

    /// Never unlink the user's file. A rename either installs the complete clip or leaves the old file in place.
    static func installExport(_ file: URL, to destination: URL) throws {
        if rename(file.path, destination.path) == 0 { return }
        let failure = errno
        guard failure == EXDEV else { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }

        // External disks and shares need a complete copy on the destination volume before the rename.
        let fm = FileManager.default
        var folder = destination.deletingLastPathComponent().appendingPathComponent(".camdwell-" + UUID().uuidString)
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) } catch {
            // The App Store's sandbox lets Camdwell write the file that was named, not a folder beside it: macOS gives
            // one on the same disk for this.
            #if os(macOS)
            folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
            #else
            throw error
            #endif
        }
        defer { try? fm.removeItem(at: folder) }
        let staged = folder.appendingPathComponent("clip.mp4")
        try fm.copyItem(at: file, to: staged)
        guard rename(staged.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// The beginning of the file in hand exactly as it was written: what the camera's pictures and sound are.
    public func beginning() -> Data? { first <= UInt64(VaultCursor.largestHeader + 256) ? bytes(0, Int(first)) : nil }

    /// How many units of sound time make a second in a file that begins so (0 when it has no sound).
    public static func soundScale(_ beginning: Data) -> Int {
        let b = [UInt8](beginning), want = Array("mdhd".utf8)
        var found = [Int]()
        if b.count >= 20 { for i in 0...(b.count - 20) where Array(b[i..<(i + 4)]) == want { found.append(i + 4) } }
        guard found.count >= 2 else { return 0 }
        let i = found[1] + 12
        return Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
    }

    /// The whole piece the picture in hand belongs to, as it was written (pictures and sound together), given a
    /// new number and moved in time: `shift` (1/90000 s) is added to where its pictures stand, and the same length
    /// of time to where its sound stands, so the two stay as far apart as they were recorded.
    /// `at` is where its pictures stood in its own file, and `length` how long they run.
    public func whole(sequence: UInt32, shift: (UInt64) -> Int64, soundScale: Int) -> (data: Data, at: UInt64, length: UInt64)? {
        guard following > here, following - here <= UInt64(VaultCursor.largestPiece), var d = bytes(here, Int(following - here)),
              let n = VaultCursor.u32(d, 0), n >= 16, n + 8 <= d.count else { return nil }
        func put(_ v: UInt64, _ i: Int, _ count: Int) { for k in 0..<count { d[d.startIndex + i + k] = UInt8(v >> UInt64(8 * (count - 1 - k)) & 255) } }
        func u64(_ i: Int) -> UInt64? {
            guard let hi = VaultCursor.u32(d, i), let lo = VaultCursor.u32(d, i + 4) else { return nil }
            return UInt64(hi) << 32 | UInt64(lo)
        }
        // first where the pictures stand, then every time in the piece is moved
        var times = [(track: Int, i: Int)](), number: Int?
        var i = 8
        while let bs = VaultCursor.u32(d, i), let bn = VaultCursor.name(d, i + 4), bs >= 8, i + bs <= n {
            defer { i += bs }
            if bn == "mfhd", bs >= 16 { number = i + 12 }
            guard bn == "traf" else { continue }
            var j = i + 8, track = 0
            while let cs = VaultCursor.u32(d, j), let cn = VaultCursor.name(d, j + 4), cs >= 8, j + cs <= i + bs {
                defer { j += cs }
                if cn == "tfhd" { track = VaultCursor.u32(d, j + 12) ?? 0 }
                if cn == "tfdt" { guard cs >= 20, d[d.startIndex + j + 8] == 1 else { return nil }; times.append((track, j + 12)) }
            }
        }
        guard let number, let v = times.first(where: { $0.track == 1 }), let stood = u64(v.i) else { return nil }
        let move = shift(stood)
        put(UInt64(sequence), number, 4)
        for t in times {
            guard let was = u64(t.i) else { return nil }
            let by = t.track == 1 ? move : Int64((Double(move) * Double(soundScale) / 90_000).rounded())
            put(UInt64(max(0, Int64(clamping: was) + by)), t.i, 8)
        }
        return (d, stood, entries.reduce(UInt64(0)) { $0 + UInt64($1.duration) })
    }

    /// On to the first picture of the next piece. False at the end of what was recorded.
    public func nextPiece() -> Bool { index = max(0, entries.count - 1); return advance() }

    /// Which file the picture in hand is in.
    public var source: URL { file.url }
}

// MARK: the sound

extension VaultCursor {
    /// What kind of sound a file that begins so holds. nil when it has none.
    static func sound(_ beginning: Data) -> AudioFormat? {
        let scale = soundScale(beginning)
        guard scale > 0 else { return nil }
        let b = [UInt8](beginning)
        for (name, kind) in [("ulaw", AudioFormat.Kind.pcmu), ("alaw", .pcma), ("mp4a", .aac)] {
            let want = Array(name.utf8)
            guard b.count >= 32 else { return nil }
            for i in 0...(b.count - 32) where Array(b[i..<(i + 4)]) == want {
                let channels = Int(b[i + 4 + 16]) << 8 | Int(b[i + 4 + 17])
                return AudioFormat(kind: kind, rate: scale, channels: min(max(channels, 1), 8))
            }
        }
        return nil
    }

    /// The sound of the piece in hand, cut into short runs, each with the moment it belongs to.
    func soundOfPiece(_ f: AudioFormat) -> [(t: Double, d: Data)] {
        guard following > here, let h = bytes(here, 8), let n = VaultCursor.u32(h, 0), n >= 16, n <= VaultCursor.largestHeader,
              UInt64(n) + 8 <= following - here, let moof = bytes(here + 8, n - 8) else { return [] }
        var i = 0
        while let bs = VaultCursor.u32(moof, i), let bn = VaultCursor.name(moof, i + 4), bs >= 8, i + bs <= moof.count {
            defer { i += bs }
            guard bn == "traf" else { continue }
            var j = i + 8, track = 0, time: UInt64 = 0, run: (flags: Int, count: Int, off: Int, at: Int)?
            while let cs = VaultCursor.u32(moof, j), let cn = VaultCursor.name(moof, j + 4), cs >= 8, j + cs <= i + bs {
                defer { j += cs }
                if cn == "tfhd" { track = VaultCursor.u32(moof, j + 12) ?? 0 }
                if cn == "tfdt", let hi = VaultCursor.u32(moof, j + 12), let lo = VaultCursor.u32(moof, j + 16) { time = UInt64(hi) << 32 | UInt64(lo) }
                if cn == "trun", let fl = VaultCursor.u32(moof, j + 8), let c = VaultCursor.u32(moof, j + 12), let o = VaultCursor.u32(moof, j + 16) {
                    run = (fl & 0xffffff, c, o, j + 20)
                }
            }
            guard track == 2, let run, run.count > 0, run.count <= 4_000_000, run.off >= n + 8 else { continue }
            let rate = Double(max(f.rate, 1)), base = file.start + Double(time) / rate
            let room = Int(min(following - here, UInt64(Int.max))) - run.off
            var out = [(t: Double, d: Data)]()
            if f.kind == .aac {
                // whole frames of 1024 samples, each with its size
                guard run.flags == 0x000201, run.count <= 100_000 else { return [] }
                var sizes = [Int](), total = 0
                for k in 0..<run.count { guard let z = VaultCursor.u32(moof, run.at + k * 4), z > 0, z <= 65_536 else { return [] }; sizes.append(z); total += z }
                guard total <= room, let d = bytes(here + UInt64(run.off), total) else { return [] }
                var at = d.startIndex
                for (k, z) in sizes.enumerated() { out.append((base + Double(k * 1024) / rate, d.subdata(in: at..<(at + z)))); at += z }
            } else {
                // G.711: a byte a sample; handed on a fiftieth of a second at a time
                let frame = min(max(f.channels, 1), 8), total = run.count * frame
                guard run.flags == 0x000001, total <= room, total <= VaultCursor.largestPicture, let d = bytes(here + UInt64(run.off), total) else { return [] }
                let step = max(f.rate / 50, 1) * frame
                var at = 0
                while at < total {
                    let z = min(step, total - at)
                    out.append((base + Double(at / frame) / rate, d.subdata(in: (d.startIndex + at)..<(d.startIndex + at + z)))); at += z
                }
            }
            return out
        }
        return []
    }
}

/// The sound of one camera's full-quality recording from a moment on, handed out as the time for it comes.
public final class VaultSound {
    public let format: AudioFormat
    private let cur: VaultCursor
    private let from: Double
    private var begin: Data
    private var waiting = [(t: Double, d: Data)]()
    private var loaded = false

    /// nil when nothing was recorded then, or what was recorded has no sound.
    public init?(_ vault: Vault, _ id: String, at t: Double) {
        guard let c = vault.cursor(id, at: t), t - c.reach <= 15, let b = c.beginning(), let f = VaultCursor.sound(b) else { return nil }
        cur = c; format = f; from = t; begin = b
    }

    /// Everything recorded before `time` that has not been handed out yet.
    public func next(until time: Double) -> [Data] {
        var out = [Data]()
        guard time.isFinite else { return out }
        var turns = 0
        while turns < 4000 {
            turns += 1
            if !loaded { waiting = cur.soundOfPiece(format).filter { $0.t >= from }; loaded = true }
            while let w = waiting.first, w.t < time { out.append(w.d); waiting.removeFirst() }
            // on to the next piece only once this one is used up and its time has come
            guard waiting.isEmpty, cur.t < time else { break }
            let was = cur.source
            guard cur.nextPiece() else { break }
            // a file with other sound (the camera was changed) ends it
            if cur.source != was { guard let b = cur.beginning(), VaultCursor.sound(b) == format else { waiting = []; break }; begin = b }
            loaded = false
        }
        return out
    }
}

extension VaultCursor {
    /// When the last picture in a file ends: looked for at the end of the file, and by walking all its pieces when
    /// the end does not tell. nil for a file that holds no complete picture.
    public static func end(of f: Vault.File) -> Double? { tailEnd(of: f) ?? walkedEnd(of: f) }

    /// The same as `walkedEnd`, from the last few megabytes alone: a long file on a share holds hundreds of pieces,
    /// and asking for each in turn takes seconds. The last whole piece is the one whose followers run unbroken to the
    /// end of the file, or to one piece that was cut short there. nil whenever there is any doubt.
    static func tailEnd(of f: Vault.File) -> Double? {
        guard let fh = try? FileHandle(forReadingFrom: f.url) else { return nil }
        defer { try? fh.close() }
        guard let h = header(fh), let size = try? fh.seekToEnd(), size > h.end,
              piece(fh, h.end, start: f.start)?.entries.first?.key == true else { return nil }
        var from = size                                              // everything from here on has been searched
        for reach in [1_000_000, 4_000_000, 16_000_000, 48_000_000] as [UInt64] {
            let begin = max(h.end, size > reach ? size - reach : 0)
            guard begin < from else { break }
            // a name that lies across the join is found too
            guard let block = bytes(fh, begin, Int(min(from + 7, size) - begin)) else { return nil }
            for i in moofs(block) {
                guard let p = piece(fh, begin + UInt64(i), start: f.start) else { continue }
                return lastEnd(fh, p, size: size, start: f.start)
            }
            from = begin
        }
        return nil
    }

    /// Where a piece may begin in `d` (the length that stands before each "moof"), the last first.
    private static func moofs(_ d: Data) -> [Int] {
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> [Int] in
            var out = [Int](), i = b.count - 8
            while i >= 0 {
                if b[i + 4] == 0x6d, b[i + 5] == 0x6f, b[i + 6] == 0x6f, b[i + 7] == 0x66 { out.append(i) }
                i -= 1
            }
            return out
        }
    }

    /// Where the last whole piece from `p` on ends, when nothing but one cut-short piece lies after it.
    private static func lastEnd(_ fh: FileHandle, _ p: Piece, size: UInt64, start: Double) -> Double? {
        var last = p, steps = 0
        while last.following < size, let next = piece(fh, last.following, start: start) {
            last = next; steps += 1
            if steps > mostPieces { return nil }
        }
        guard cutShort(fh, last.following, size: size) else { return nil }
        return last.start + Double(last.entries.reduce(UInt64(0)) { $0 + UInt64($1.duration) }) / 90_000
    }

    /// Whether the file stops at `offset`, or in the middle of a piece that begins there.
    private static func cutShort(_ fh: FileHandle, _ offset: UInt64, size: UInt64) -> Bool {
        guard offset + 8 <= size else { return true }
        guard let top = bytes(fh, offset, 8), name(top, 4) == "moof", let n = u32(top, 0), n >= 16, n <= largestHeader else { return false }
        guard offset + UInt64(n) + 8 <= size else { return true }
        guard let mh = bytes(fh, offset + UInt64(n), 8), name(mh, 4) == "mdat", let mn = u32(mh, 0), mn >= 8 else { return false }
        return offset + UInt64(n) + UInt64(mn) > size
    }

    /// Whether the file can be read, to its very end, at this moment.
    static func readable(_ f: Vault.File) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: f.url) else { return false }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd() else { return false }
        return size == 0 || bytes(fh, size - 1, 1) != nil
    }

    /// Found by walking the file's pieces from the first (their sizes only, not the pictures).
    static func walkedEnd(of f: Vault.File) -> Double? {
        guard let c = VaultCursor(files: [f], at: .greatestFiniteMagnitude) else { return nil }
        var n = 0
        while n < 5_000_000, c.advance() { n += 1 }
        return c.t + Double(c.entries[c.index].duration) / 90_000
    }
}

extension Vault {
    /// The stretches of a camera's full-quality recording that lie between two moments, oldest first.
    ///
    /// A file that ran its full length and was followed at once by the next is taken to reach it; the file being
    /// written reaches the last picture written; any other file (the camera went away, the server stopped) is
    /// measured once and remembered, so that a break in the recording shows as a break.
    public func spans(_ id: String, from: Double, to: Double) -> [(start: Double, end: Double)] {
        var out = [(start: Double, end: Double)]()
        for p in pieces(id, from: from, to: to) {
            if let l = out.last, p.start - l.end <= 2 { out[out.count - 1].end = max(l.end, p.end) } else { out.append((p.start, p.end)) }
        }
        return out
    }

    /// A camera's full-quality files that hold anything between two moments, oldest first: when each begins, where
    /// its last picture ends (found as told at `spans`), and how big it is.
    public func pieces(_ id: String, from: Double, to: Double) -> [(start: Double, end: Double, bytes: Int64)] {
        let list = files(id), state = writing(id)
        var out = [(start: Double, end: Double, bytes: Int64)]()
        for (i, f) in list.enumerated() where f.start < to && (i + 1 < list.count ? list[i + 1].start > from : true) {
            var end: Double
            if f.url == state.open { end = max(f.start, state.last) }
            else if i + 1 < list.count, Vault.runsOn(f, into: list[i + 1]) { end = list[i + 1].start }
            else { end = measured(f) }
            if i + 1 < list.count { end = min(end, list[i + 1].start) }
            guard end > f.start, end > from else { continue }
            out.append((f.start, end, f.bytes))
        }
        return out
    }

    /// A place in a camera's full-quality recording at or just before the moment `t`. nil when there is nothing
    /// from before then.
    public func cursor(_ id: String, at t: Double) -> VaultCursor? {
        VaultCursor(files: files(id), at: t, more: { [weak self] in self?.files(id) ?? [] })
    }
}
