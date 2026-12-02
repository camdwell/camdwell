import Foundation

/// One ordinary (not fragmented) MP4 file read picture by picture, as a recorder such as Synology Surveillance
/// Station writes them: the list of pictures at the front, the pictures themselves after it. Only the video is read.
public final class MP4File {
    public struct Sample {
        /// Where the picture lies in the file, how long it is, when it is shown (seconds from the start of the file)
        /// and whether it is a complete picture that playing can start from.
        public let offset: UInt64
        public let size: Int
        public let t: Double
        public let key: Bool
    }

    public let codec: RTSPClient.Codec
    /// The stream's parameter sets, in the order the rest of Camdwell expects: SPS, PPS (H.264) or VPS, SPS, PPS (H.265).
    public let sets: [Data]
    public let samples: [Sample]
    /// The recording's sound, when it has some in a form Camdwell plays (G.711 or AAC), and its packets in order.
    public let sound: AudioFormat?
    public let packets: [Sample]
    /// How long the pictures listed so far run, in seconds.
    public var duration: Double { samples.last.map { $0.t } ?? 0 }

    private let lengthSize: Int
    private let handle: FileHandle
    private let lock = NSLock()

    /// nil when the file is not an MP4 with H.264 or H.265 video that can be read this way.
    /// `span` is how long the file is known to run in real time (the gap to the file after it), when that is known.
    public init?(path: String, span: Double? = nil) {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value ?? 0
        // the list of pictures ("moov") is found by walking the file's top-level boxes; it is read whole, the rest is not
        var at: UInt64 = 0
        var moov: [UInt8]?
        while at + 8 <= size, moov == nil {
            h.seek(toFileOffset: at)
            let head = [UInt8](h.readData(ofLength: 16))
            guard head.count >= 8 else { break }
            var len = UInt64(MP4File.u32(head, 0)), hl: UInt64 = 8
            if len == 1, head.count >= 16 { len = MP4File.u64(head, 8); hl = 16 }
            if len == 0 { len = size - at }
            guard len >= hl else { break }
            if head[4] == 0x6d, head[5] == 0x6f, head[6] == 0x6f, head[7] == 0x76 {           // "moov"
                guard len <= 64_000_000 else { break }
                h.seek(toFileOffset: at + hl)
                moov = [UInt8](h.readData(ofLength: Int(len - hl)))
            }
            at += len
        }
        guard let b = moov, let v = MP4File.videoTrack(b, fileSize: size) else { try? h.close(); return nil }
        handle = h; codec = v.codec; sets = v.sets; lengthSize = v.lengthSize
        let a = MP4File.soundTrack(b, fileSize: size)
        if let a { sound = a.format; packets = a.packets } else { sound = nil; packets = [] }
        // Some recorders stamp every picture as if the camera kept its nominal rate: a camera that sends fewer makes
        // a half-hour file whose pictures claim to cover twenty minutes. The sound keeps true time, and so does the
        // start of the next file; where the pictures disagree with them by more than a little, their times are
        // stretched to fit, so that a moment asked for is the moment shown.
        var real: Double?
        if let last = a?.packets.last, last.t > 3 { real = last.t } else if let span, span > 3, span < 4000 { real = span }
        if let real, let end = v.samples.last?.t, end > 3, abs(real / end - 1) > 0.02, real / end < 4, real / end > 0.25 {
            let k = real / end
            samples = v.samples.map { Sample(offset: $0.offset, size: $0.size, t: $0.t * k, key: $0.key) }
        } else { samples = v.samples }
    }

    /// One packet of the recording's sound, as it lies in the file (G.711 samples, or one AAC frame).
    public func packet(_ i: Int) -> Data? {
        guard i >= 0, i < packets.count else { return nil }
        let s = packets[i]
        lock.lock()
        handle.seek(toFileOffset: s.offset)
        let d = handle.readData(ofLength: s.size)
        lock.unlock()
        guard d.count == s.size else { return nil }
        return sound?.kind == .aac ? MP4File.bareAAC(d) : d
    }

    /// One AAC frame without the "ADTS" header some recorders leave in front of it inside the file: players are
    /// given the bare frame. A frame that has no such header is returned as it is.
    static func bareAAC(_ d: Data) -> Data {
        let b = [UInt8](d.prefix(9))
        // twelve set bits, then a layer of zero: the mark of an ADTS header; it is 7 bytes, or 9 with its checksum
        guard b.count >= 7, b[0] == 0xff, b[1] & 0xf6 == 0xf0 else { return d }
        let head = b[1] & 1 == 1 ? 7 : 9
        // the header gives the frame's whole length: it must be this packet's, or this is not a header at all
        let length = Int(b[3] & 3) << 11 | Int(b[4]) << 3 | Int(b[5]) >> 5
        guard length == d.count, d.count > head else { return d }
        return d.subdata(in: (d.startIndex + head)..<d.endIndex)
    }

    deinit { try? handle.close() }

    /// The last complete picture at or before a moment (seconds from the start of the file).
    public func keyIndex(atOrBefore t: Double) -> Int? {
        guard !samples.isEmpty else { return nil }
        // the pictures are in time order: find the last one not after t, then step back to a complete picture
        var lo = 0, hi = samples.count - 1
        guard samples[0].t <= t else { return nil }
        while lo < hi { let mid = (lo + hi + 1) / 2; if samples[mid].t <= t { lo = mid } else { hi = mid - 1 } }
        var i = lo
        while i >= 0, !samples[i].key { i -= 1 }
        return i >= 0 ? i : nil
    }

    /// One picture's parts, without the parameter sets and markers a player is given separately.
    public func read(_ i: Int) -> [Data]? {
        guard i >= 0, i < samples.count else { return nil }
        let s = samples[i]
        lock.lock()
        handle.seek(toFileOffset: s.offset)
        let d = handle.readData(ofLength: s.size)
        lock.unlock()
        guard d.count == s.size else { return nil }
        let bytes = [UInt8](d)
        var out = [Data](), p = 0
        while p + lengthSize <= bytes.count {
            var n = 0
            for k in 0..<lengthSize { n = n << 8 | Int(bytes[p + k]) }
            p += lengthSize
            guard n > 0, p + n <= bytes.count else { break }
            let first = bytes[p]
            let type = codec == .h264 ? Int(first & 0x1f) : Int((first >> 1) & 0x3f)
            // parameter sets and access-unit markers travel separately
            let skip = codec == .h264 ? (type == 7 || type == 8 || type == 9) : (type == 32 || type == 33 || type == 34 || type == 35)
            if !skip { out.append(Data(bytes[p..<(p + n)])) }
            p += n
        }
        return out.isEmpty ? nil : out
    }

    // MARK: reading the list of pictures

    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i >= 0, i + 4 <= b.count else { return 0 }
        return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
    private static func u64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u32(b, i)) << 32 | UInt64(u32(b, i + 4)) }
    private static func u16(_ b: [UInt8], _ i: Int) -> Int { i >= 0 && i + 2 <= b.count ? Int(b[i]) << 8 | Int(b[i + 1]) : 0 }

    /// The boxes directly inside a stretch of bytes: each one's four-letter name and where its contents lie.
    private static func boxes(_ b: [UInt8], _ r: Range<Int>) -> [(String, Range<Int>)] {
        var out = [(String, Range<Int>)](), p = r.lowerBound
        while p + 8 <= r.upperBound {
            var len = Int(u32(b, p)), hl = 8
            if len == 1 { guard p + 16 <= r.upperBound else { break }; len = Int(truncatingIfNeeded: u64(b, p + 8)); hl = 16 }
            if len == 0 { len = r.upperBound - p }
            guard len >= hl, p + len <= r.upperBound else { break }
            out.append((String(decoding: b[(p + 4)..<(p + 8)], as: UTF8.self), (p + hl)..<(p + len)))
            p += len
        }
        return out
    }
    private static func first(_ name: String, _ b: [UInt8], _ r: Range<Int>) -> Range<Int>? { boxes(b, r).first { $0.0 == name }?.1 }

    /// The pictures (or packets of sound) a track lists: where each lies, how long it is and when it is due.
    private static func table(_ b: [UInt8], _ stbl: Range<Int>, scale: Double, fileSize: UInt64) -> [Sample] {
        guard let stsz = first("stsz", b, stbl), let stsc = first("stsc", b, stbl), let stts = first("stts", b, stbl) else { return [] }
        let fixed = Int(u32(b, stsz.lowerBound + 4)), count = Int(u32(b, stsz.lowerBound + 8))
        guard count > 0, count < 5_000_000, fixed > 0 || stsz.lowerBound + 12 + count * 4 <= stsz.upperBound else { return [] }
        // where each chunk of pictures starts
        var chunks = [UInt64]()
        if let co = first("stco", b, stbl) {
            let n = min(Int(u32(b, co.lowerBound + 4)), (co.count - 8) / 4)
            chunks.reserveCapacity(n)
            for i in 0..<max(n, 0) { chunks.append(UInt64(u32(b, co.lowerBound + 8 + i * 4))) }
        } else if let co = first("co64", b, stbl) {
            let n = min(Int(u32(b, co.lowerBound + 4)), (co.count - 8) / 8)
            chunks.reserveCapacity(n)
            for i in 0..<max(n, 0) { chunks.append(u64(b, co.lowerBound + 8 + i * 8)) }
        }
        guard !chunks.isEmpty else { return [] }
        // how many pictures each chunk holds: runs of (first chunk, pictures per chunk)
        let runs = min(Int(u32(b, stsc.lowerBound + 4)), (stsc.count - 8) / 12)
        guard runs > 0 else { return [] }
        // which pictures are complete ones (all of them when the file does not say)
        var keys = Set<Int>()
        let stss = first("stss", b, stbl)
        if let k = stss {
            let n = min(Int(u32(b, k.lowerBound + 4)), (k.count - 8) / 4)
            for i in 0..<max(n, 0) { keys.insert(Int(u32(b, k.lowerBound + 8 + i * 4)) - 1) }
        }
        // when each picture is shown: runs of (how many, how far apart)
        let spans = min(Int(u32(b, stts.lowerBound + 4)), (stts.count - 8) / 8)
        var span = 0, left = spans > 0 ? Int(u32(b, stts.lowerBound + 8)) : 0, delta = spans > 0 ? Double(u32(b, stts.lowerBound + 12)) : 0
        var clock = 0.0

        var out = [Sample]()
        out.reserveCapacity(count)
        var i = 0, run = 0
        for c in 0..<chunks.count {
            while run + 1 < runs, Int(u32(b, stsc.lowerBound + 8 + (run + 1) * 12)) <= c + 1 { run += 1 }
            let per = Int(u32(b, stsc.lowerBound + 8 + run * 12 + 4))
            var off = chunks[c]
            for _ in 0..<per {
                guard i < count else { break }
                let size = fixed > 0 ? fixed : Int(u32(b, stsz.lowerBound + 12 + i * 4))
                // a file still being written lists only what is safely on disk; anything past its end is left out
                if size > 0, off + UInt64(size) <= fileSize { out.append(Sample(offset: off, size: size, t: clock / scale, key: stss == nil || keys.contains(i))) }
                off += UInt64(size)
                clock += delta
                left -= 1
                if left <= 0, span + 1 < spans { span += 1; left = Int(u32(b, stts.lowerBound + 8 + span * 8)); delta = Double(u32(b, stts.lowerBound + 12 + span * 8)) }
                i += 1
            }
            if i >= count { break }
        }
        return out
    }

    private static func soundTrack(_ b: [UInt8], fileSize: UInt64) -> (format: AudioFormat, packets: [Sample])? {
        for (name, trak) in boxes(b, 0..<b.count) where name == "trak" {
            guard let mdia = first("mdia", b, trak), let hdlr = first("hdlr", b, mdia), hdlr.count >= 12,
                  String(decoding: b[(hdlr.lowerBound + 8)..<(hdlr.lowerBound + 12)], as: UTF8.self) == "soun",
                  let mdhd = first("mdhd", b, mdia), let minf = first("minf", b, mdia), let stbl = first("stbl", b, minf) else { continue }
            let scale = Double(b[mdhd.lowerBound] == 1 ? u32(b, mdhd.lowerBound + 20) : u32(b, mdhd.lowerBound + 12))
            guard scale > 0, let stsd = first("stsd", b, stbl), let entry = boxes(b, (stsd.lowerBound + 8)..<stsd.upperBound).first, entry.1.count >= 28 else { continue }
            let kind: AudioFormat.Kind
            switch entry.0 {
            case "ulaw": kind = .pcmu
            case "alaw": kind = .pcma
            case "mp4a": kind = .aac
            default: continue
            }
            // the sample entry gives the channels and the rate (as 16.16); the track's own clock is the rate when it does not
            let channels = max(u16(b, entry.1.lowerBound + 16), 1)
            var rate = Int(u32(b, entry.1.lowerBound + 24) >> 16)
            if rate == 0 || kind == .aac { rate = Int(scale) }
            var out = table(b, stbl, scale: scale, fileSize: fileSize)
            guard !out.isEmpty else { continue }
            if kind != .aac {
                // G.711 may be listed a sample (one byte) at a time: neighbours that lie together are handed out as one packet
                var joined = [Sample]()
                joined.reserveCapacity(out.count / 8 + 1)
                for s in out {
                    if let l = joined.last, l.offset + UInt64(l.size) == s.offset, l.size + s.size <= 800 {
                        joined[joined.count - 1] = Sample(offset: l.offset, size: l.size + s.size, t: l.t, key: true)
                    } else { joined.append(s) }
                }
                out = joined
            }
            return (AudioFormat(kind: kind, rate: rate, channels: min(channels, 2)), out)
        }
        return nil
    }

    private static func videoTrack(_ b: [UInt8], fileSize: UInt64) -> (codec: RTSPClient.Codec, sets: [Data], lengthSize: Int, samples: [Sample])? {
        for (name, trak) in boxes(b, 0..<b.count) where name == "trak" {
            guard let mdia = first("mdia", b, trak), let hdlr = first("hdlr", b, mdia), hdlr.count >= 12,
                  String(decoding: b[(hdlr.lowerBound + 8)..<(hdlr.lowerBound + 12)], as: UTF8.self) == "vide",
                  let mdhd = first("mdhd", b, mdia), let minf = first("minf", b, mdia), let stbl = first("stbl", b, minf) else { continue }
            let scale = Double(b[mdhd.lowerBound] == 1 ? u32(b, mdhd.lowerBound + 20) : u32(b, mdhd.lowerBound + 12))
            guard scale > 0, let stsd = first("stsd", b, stbl), let entry = boxes(b, (stsd.lowerBound + 8)..<stsd.upperBound).first,
                  entry.1.count > 78 else { continue }
            // the sample entry: 78 bytes about the picture, then the box holding the parameter sets
            let inner = boxes(b, (entry.1.lowerBound + 78)..<entry.1.upperBound)
            var codec = RTSPClient.Codec.h264, sets = [Data](), lengthSize = 4
            if let c = inner.first(where: { $0.0 == "avcC" })?.1, c.count > 7 {
                var p = c.lowerBound
                lengthSize = Int(b[p + 4] & 3) + 1
                var sps = [Data](), pps = [Data]()
                var n = Int(b[p + 5] & 31); p += 6
                while n > 0, p + 2 <= c.upperBound { let l = u16(b, p); p += 2; guard p + l <= c.upperBound else { break }; sps.append(Data(b[p..<(p + l)])); p += l; n -= 1 }
                guard p < c.upperBound else { continue }
                n = Int(b[p]); p += 1
                while n > 0, p + 2 <= c.upperBound { let l = u16(b, p); p += 2; guard p + l <= c.upperBound else { break }; pps.append(Data(b[p..<(p + l)])); p += l; n -= 1 }
                guard let s = sps.first, let q = pps.first else { continue }
                sets = [s, q]
            } else if let c = inner.first(where: { $0.0 == "hvcC" })?.1, c.count > 23 {
                codec = .h265
                var p = c.lowerBound
                lengthSize = Int(b[p + 21] & 3) + 1
                var arrays = Int(b[p + 22]); p += 23
                var found = [Int: Data]()
                while arrays > 0, p + 3 <= c.upperBound {
                    let type = Int(b[p] & 0x3f); var n = u16(b, p + 1); p += 3
                    while n > 0, p + 2 <= c.upperBound { let l = u16(b, p); p += 2; guard p + l <= c.upperBound else { break }; if found[type] == nil { found[type] = Data(b[p..<(p + l)]) }; p += l; n -= 1 }
                    arrays -= 1
                }
                guard let v = found[32], let s = found[33], let q = found[34] else { continue }
                sets = [v, s, q]
            } else { continue }

            let out = table(b, stbl, scale: scale, fileSize: fileSize)
            guard !out.isEmpty else { continue }
            return (codec, sets, lengthSize, out)
        }
        return nil
    }
}

/// Recordings kept by a Synology Surveillance Station, read from its shared folder: one folder per camera, in it one
/// folder per half day, in those one MP4 file per half hour, named with the moment it starts. Nothing is ever written.
public final class RecordedArchive {
    public struct Piece: Equatable {
        public let path: String
        /// When the file starts, in seconds since 1970.
        public let start: Double
    }

    public let root: String
    private let lock = NSLock()
    private var folders = [String: String]()          // camera address -> its folder's name
    private var names = [String: String]()            // camera name, plainly -> its folder's name
    private var foldersAt = 0.0
    private var lists = [String: (at: Double, pieces: [Piece])]()

    /// nil when there is no such folder.
    public init?(root: String) {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &dir), dir.boolValue else { return nil }
        self.root = root
    }

    /// The folder that holds the recordings of a camera, when the recorder has that camera.
    ///
    /// A camera is known by its address when the recorder reaches it at the same one. A camera both sides reach
    /// through something else (a relay, a tunnel: each then sees a different address, and several cameras may share
    /// one) is known by its name instead: the recorder's folder for a camera carries the camera's name.
    public func folder(ip: String, name: String? = nil) -> String? {
        let now = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        if now - foldersAt > 300 {
            var found = [String: String](), shared = Set<String>(), named = [String: String]()
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).sorted() where !name.hasPrefix("@") && !name.hasPrefix(".") {
                // each camera's folder says which camera it is
                guard let d = FileManager.default.contents(atPath: root + "/" + name + "/cam_settings.conf"),
                      let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
                named[RecordedArchive.plain(name)] = name
                guard let host = o["hostname"] as? String, !host.isEmpty else { continue }
                if found[host] == nil { found[host] = name } else { shared.insert(host) }
            }
            // an address several cameras share says nothing about which of them is meant
            for h in shared { found[h] = nil }
            folders = found; names = named; foldersAt = now
        }
        if let f = folders[ip] { return f }
        return name.flatMap { names[RecordedArchive.plain($0)] }
    }

    /// A name with capitals and spare spaces set aside, for comparing.
    private static func plain(_ s: String) -> String { s.lowercased().split(separator: " ").joined(separator: " ") }

    /// Every recorded file of a camera, oldest first. The list is looked up again after half a minute.
    public func pieces(_ folder: String) -> [Piece] {
        let now = Date().timeIntervalSince1970
        lock.lock()
        if let l = lists[folder], now - l.at < 30 { lock.unlock(); return l.pieces }
        lock.unlock()
        let base = root + "/" + folder
        var out = [Piece]()
        for day in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] where day.first?.isNumber == true {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: base + "/" + day)) ?? [] where file.hasSuffix(".mp4") && !file.hasPrefix(".") {      // not the side-files a Mac leaves on a share
                // "Garden-20261130-130318-1796036598352-7.mp4": the long number is the start, in thousandths of a second
                let parts = file.dropLast(4).split(separator: "-")
                guard parts.count >= 4, let ms = Double(parts[parts.count - 2]), ms > 1_000_000_000_000 else { continue }
                out.append(Piece(path: base + "/" + day + "/" + file, start: ms / 1000))
            }
        }
        out.sort { $0.start < $1.start }
        lock.lock(); lists[folder] = (now, out); lock.unlock()
        return out
    }

    /// The file that holds a moment: the last one that starts at or before it.
    public func piece(_ folder: String, at t: Double) -> Piece? { pieces(folder).last { $0.start <= t } }
    public func next(_ folder: String, after p: Piece) -> Piece? { pieces(folder).first { $0.start > p.start } }
    /// Opens a recorded file, telling it how long it really runs when the file after it shows that.
    public func open(_ folder: String, _ p: Piece) -> MP4File? {
        MP4File(path: p.path, span: next(folder, after: p).map { $0.start - p.start })
    }
    /// The earliest recorded moment of a camera.
    public func earliest(_ folder: String) -> Double? { pieces(folder).first?.start }
}

/// A place in a camera's archived recording, moved forward one picture at a time across the half-hour files.
public final class ArchiveCursor {
    public let codec: RTSPClient.Codec
    public let sets: [Data]
    /// The picture now under the cursor: when it was recorded (seconds since 1970) and whether it is a complete one.
    public private(set) var t: Double
    public private(set) var key: Bool

    private let archive: RecordedArchive
    private let folder: String
    private var piece: RecordedArchive.Piece
    private var file: MP4File
    private var index: Int

    /// Starts at the last complete picture at or before `t`. nil when nothing was recorded within a quarter of a
    /// minute of that moment.
    public init?(_ archive: RecordedArchive, folder: String, at t: Double) {
        guard let p = archive.piece(folder, at: t), let f = archive.open(folder, p), let i = f.keyIndex(atOrBefore: t - p.start),
              t - (p.start + f.duration) <= 15 else { return nil }
        self.archive = archive; self.folder = folder; piece = p; file = f; index = i
        codec = f.codec; sets = f.sets
        self.t = p.start + f.samples[i].t; key = f.samples[i].key
    }

    /// The parts of the picture under the cursor.
    public func read() -> [Data]? { file.read(index) }

    /// Moves to the next picture. False at the end of this stretch of recording (a gap, a change in the picture's
    /// settings, or the present moment, after waiting a little for more to be written).
    public func advance() -> Bool {
        if index + 1 < file.samples.count { index += 1; set(); return true }
        // the end of the file as it was read. A file still being recorded has grown since: look again
        for attempt in 0..<4 {
            if let n = archive.next(folder, after: piece) {
                // the next half hour, if it follows on
                guard n.start - (piece.start + file.duration) <= 15, let f = archive.open(folder, n), f.codec == codec, f.sets == sets,
                      let i = f.samples.firstIndex(where: { $0.key }) else { return false }
                piece = n; file = f; index = i; set(); return true
            }
            guard let again = archive.open(folder, piece), again.codec == codec, again.sets == sets else { return false }
            if again.samples.count > index + 1 { file = again; index += 1; set(); return true }
            if attempt < 3 { usleep(700_000) }
        }
        return false
    }

    private func set() { let s = file.samples[index]; t = piece.start + s.t; key = s.key }
}

/// The sound of a camera's archived recording from a moment on, handed out as it falls due, across the half-hour files.
public final class ArchiveSound {
    public let format: AudioFormat
    private let archive: RecordedArchive
    private let folder: String
    private var piece: RecordedArchive.Piece
    private var file: MP4File
    private var index: Int

    /// nil when nothing was recorded then, or the recording has no sound Camdwell plays.
    public init?(_ archive: RecordedArchive, folder: String, at t: Double) {
        guard let p = archive.piece(folder, at: t), let f = archive.open(folder, p), let fmt = f.sound, t - (p.start + f.duration) <= 15 else { return nil }
        self.archive = archive; self.folder = folder; piece = p; file = f; format = fmt
        index = f.packets.firstIndex { $0.t >= t - p.start } ?? f.packets.count
    }

    /// Every packet due up to a moment (seconds since 1970), in order. Empty when none is due yet, or the recording has ended.
    public func next(until: Double) -> [Data] {
        var out = [Data]()
        while out.count < 400 {
            if index < file.packets.count {
                guard piece.start + file.packets[index].t <= until else { break }
                if let d = file.packet(index) { out.append(d) }
                index += 1
                continue
            }
            // the end of the file as it was read: the next half hour if it follows on, or more of a file still being written
            if let n = archive.next(folder, after: piece) {
                guard n.start - (piece.start + file.duration) <= 15, n.start <= until, let f = archive.open(folder, n), f.sound == format else { break }
                piece = n; file = f; index = 0
            } else {
                guard let again = archive.open(folder, piece), again.sound == format, again.packets.count > index else { break }
                file = again
            }
        }
        return out
    }
}
