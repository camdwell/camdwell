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

    private var files: [Vault.File]
    private let more: () -> [Vault.File]
    private var file: Vault.File
    private var fh: FileHandle
    private var first: UInt64 = 0                 // where the pieces of the open file begin
    private var entries = [(size: Int, duration: UInt32, key: Bool)]()
    private var index = 0
    private var at: UInt64 = 0                    // where the picture in hand lies in the file
    private var following: UInt64 = 0             // where the piece after this one begins

    static let largestHeader = 1_000_000
    static let largestPicture = 48_000_000

    /// The picture a viewer asking for the moment `t` starts from: the complete picture at or before it. nil when
    /// nothing of the camera was recorded before `t`. `more` is asked for the list again when the end is reached,
    /// so that a viewer who catches up with the present carries on into files made since.
    public init?(files list: [Vault.File], at t: Double, more: @escaping () -> [Vault.File] = { [] }) {
        let sorted = list.sorted { $0.start < $1.start }
        // the newest file that starts at or before the moment; one that turns out to hold nothing gives way to the one before
        var i = (sorted.lastIndex { $0.start <= t }) ?? -1
        var found: (Vault.File, FileHandle, RTSPClient.Codec, [Data], UInt64)?
        var tried = 0
        while i >= 0, tried < 3, found == nil {
            if let fh = try? FileHandle(forReadingFrom: sorted[i].url) {
                if let h = VaultCursor.header(fh) { found = (sorted[i], fh, h.codec, h.sets, h.end) } else { try? fh.close() }
            }
            if found == nil { i -= 1; tried += 1 }
        }
        guard let f = found else { return nil }
        files = sorted; self.more = more
        file = f.0; fh = f.1; codec = f.2; sets = f.3; first = f.4
        self.t = f.0.start; key = false
        // the last piece that starts on a complete picture at or before the moment
        var offset = first, best: UInt64?
        while let p = piece(offset) {
            if p.start > t, best != nil { break }
            if p.entries.first?.key == true { best = offset }
            if p.start > t { break }
            offset = p.following
        }
        guard let b = best, take(b) else { return nil }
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
        // the end of this file: on to the next one, if there is one
        var list = files
        if list.last?.url == file.url { list = more().sorted { $0.start < $1.start }; files = list }
        guard let next = list.first(where: { $0.start > file.start }), let nfh = try? FileHandle(forReadingFrom: next.url),
              let h = VaultCursor.header(nfh) else { return false }
        guard h.codec == codec, h.sets == sets else { try? nfh.close(); return false }
        let old = (file, fh, first)
        file = next; fh = nfh; first = h.end
        if take(first) { try? old.1.close(); return true }
        try? nfh.close()
        (file, fh, first) = old
        return false
    }

    // MARK: the file

    private func bytes(_ offset: UInt64, _ count: Int) -> Data? {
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
    private func piece(_ offset: UInt64) -> Piece? {
        guard let size = try? fh.seekToEnd(), offset + 16 <= size, let h = bytes(offset, 8),
              VaultCursor.name(h, 4) == "moof", let n = VaultCursor.u32(h, 0), n >= 16, n <= VaultCursor.largestHeader,
              offset + UInt64(n) + 8 <= size, let moof = bytes(offset + 8, n - 8),
              let mh = bytes(offset + UInt64(n), 8), VaultCursor.name(mh, 4) == "mdat", let mn = VaultCursor.u32(mh, 0), mn >= 8,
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
                return Piece(start: file.start + Double(time) / 90_000, entries: entries, data: data, following: following)
            }
        }
        return nil
    }

    /// Makes the first picture of the piece at `offset` the one in hand.
    private func take(_ offset: UInt64) -> Bool {
        guard let p = piece(offset) else { return false }
        entries = p.entries; index = 0; at = p.data; following = p.following
        t = p.start; key = p.entries[0].key
        return true
    }
}

extension Vault {
    /// A place in a camera's full-quality recording at or just before the moment `t`. nil when there is nothing
    /// from before then.
    public func cursor(_ id: String, at t: Double) -> VaultCursor? {
        VaultCursor(files: files(id), at: t, more: { [weak self] in self?.files(id) ?? [] })
    }
}
