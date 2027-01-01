import Foundation

// Video for web browsers. A browser cannot play a camera's stream as it comes, but it can play the very same
// compressed pictures once they are wrapped as "fragmented MP4". Nothing is decoded or re-encoded here: each frame
// is put in an envelope the browser understands, which is why this costs almost no processing.

/// Reads a run of bits (used to pull the picture size out of a stream's parameter sets).
struct BitReader {
    private let b: [UInt8]
    private var pos = 0
    var ok = true

    /// `nal` is one parameter set; the "emulation prevention" bytes the stream adds (00 00 03) are taken out first.
    init(nal: Data) {
        var out = [UInt8]()
        var zeros = 0
        for x in nal {
            if zeros >= 2 && x == 3 { zeros = 0; continue }
            zeros = x == 0 ? zeros + 1 : 0
            out.append(x)
        }
        b = out
    }

    mutating func bits(_ n: Int) -> UInt32 {
        var v: UInt32 = 0
        for _ in 0..<n {
            guard pos < b.count * 8 else { ok = false; return 0 }
            v = v << 1 | UInt32((b[pos / 8] >> UInt8(7 - pos % 8)) & 1)
            pos += 1
        }
        return v
    }
    mutating func skip(_ n: Int) { pos += n; if pos > b.count * 8 { ok = false } }
    mutating func ue() -> UInt32 {
        var zeros = 0
        while bits(1) == 0 { zeros += 1; if !ok || zeros > 31 { ok = false; return 0 } }
        let v = zeros == 0 ? 0 : (1 << UInt32(zeros)) - 1 + bits(zeros)
        // no real value comes near this; a larger one would not fit the sums made with it
        if v > 0x3fff_ffff { ok = false; return 0 }
        return v
    }
    mutating func se() -> Int32 { let k = ue(); return k & 1 == 1 ? Int32((k + 1) / 2) : -Int32(k / 2) }
}

/// What a browser needs to know about a stream before it can play it.
public struct VideoTrack: Equatable {
    public let codec: RTSPClient.Codec
    public let width: Int
    public let height: Int
    /// The parameter sets, in the order the stream gives them (H.264: SPS, PPS; H.265: VPS, SPS, PPS).
    public let sets: [Data]
    /// The codec name in the form browsers ask for, e.g. "avc1.640028".
    public let codecString: String
    public var mime: String { "video/mp4; codecs=\"\(codecString)\"" }
    // H.265 only: the profile fields copied into the MP4 header
    let ptl: [UInt8]            // 12 bytes: space/tier/profile, 4 compatibility, 6 constraint, level
    let chroma: UInt8, lumaDepth: UInt8, chromaDepth: UInt8

    /// True when `o` is the same kind and size of picture and differs, if at all, only in the parameter sets
    /// themselves. Some cameras alter a set every few seconds (the starting quality, under their space-saving
    /// encoding): a recording file carries on through that, with the altered sets written beside the pictures.
    public func sameShape(as o: VideoTrack) -> Bool {
        codec == o.codec && width == o.width && height == o.height && sets.count == o.sets.count && codecString == o.codecString
            && ptl == o.ptl && chroma == o.chroma && lumaDepth == o.lumaDepth && chromaDepth == o.chromaDepth
    }
}

public enum FMP4 {
    public static let timescale: UInt32 = 90_000

    /// Whether two lots of parameter sets describe the same size and kind of picture (see `VideoTrack.sameShape`).
    /// Sets that cannot be understood are the same only as themselves.
    public static func sameShape(_ a: (codec: RTSPClient.Codec, sets: [Data]), _ b: (codec: RTSPClient.Codec, sets: [Data])) -> Bool {
        if a.codec == b.codec && a.sets == b.sets { return true }
        guard let x = track(a.codec, a.sets), let y = track(b.codec, b.sets) else { return false }
        return x.sameShape(as: y)
    }

    /// Works out the picture size and codec name from a stream's parameter sets. nil when they cannot be read.
    public static func track(_ codec: RTSPClient.Codec, _ sets: [Data]) -> VideoTrack? {
        codec == .h264 ? h264(sets) : h265(sets)
    }

    private static func h264(_ sets: [Data]) -> VideoTrack? {
        guard sets.count >= 2, sets[0].count > 4 else { return nil }
        let sps = sets[0]
        var r = BitReader(nal: sps)
        r.skip(8)                                   // NAL header
        let profile = r.bits(8); r.skip(16)
        _ = r.ue()
        var chroma: UInt32 = 1
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile) {
            chroma = r.ue()
            if chroma == 3 { r.skip(1) }
            _ = r.ue(); _ = r.ue(); r.skip(1)
            if r.bits(1) == 1 {                      // scaling matrices: read past them
                for i in 0..<(chroma == 3 ? 12 : 8) where r.bits(1) == 1 {
                    var last: Int32 = 8, next: Int32 = 8
                    for _ in 0..<(i < 6 ? 16 : 64) {
                        if next != 0 { next = Int32((Int64(last) + Int64(r.se()) + 256) % 256) }
                        last = next == 0 ? last : next
                    }
                }
            }
        }
        _ = r.ue()
        let poc = r.ue()
        if poc == 0 { _ = r.ue() } else if poc == 1 {
            r.skip(1); _ = r.se(); _ = r.se()
            let n = r.ue(); guard n < 256 else { return nil }
            for _ in 0..<n { _ = r.se() }
        }
        _ = r.ue(); r.skip(1)
        let wMbs = r.ue() + 1, hUnits = r.ue() + 1
        let frameOnly = r.bits(1)
        if frameOnly == 0 { r.skip(1) }
        r.skip(1)
        var cl: UInt32 = 0, cr: UInt32 = 0, ct: UInt32 = 0, cb: UInt32 = 0
        if r.bits(1) == 1 { cl = r.ue(); cr = r.ue(); ct = r.ue(); cb = r.ue() }
        guard r.ok, wMbs < 1000, hUnits < 1000, chroma <= 3, max(cl, cr, ct, cb) < 20000 else { return nil }
        let cx: UInt32 = chroma == 0 || chroma == 3 ? 1 : 2, cy: UInt32 = (chroma == 1 ? 2 : 1) * (2 - frameOnly)
        let w = Int(wMbs * 16) - Int((cl + cr) * cx), h = Int((2 - frameOnly) * hUnits * 16) - Int((ct + cb) * cy)
        guard w > 0, h > 0 else { return nil }
        let name = "avc1." + [sps[sps.startIndex + 1], sps[sps.startIndex + 2], sps[sps.startIndex + 3]].map { String(format: "%02x", $0) }.joined()
        return VideoTrack(codec: .h264, width: w, height: h, sets: Array(sets.prefix(2)), codecString: name, ptl: [], chroma: 1, lumaDepth: 0, chromaDepth: 0)
    }

    private static func h265(_ sets: [Data]) -> VideoTrack? {
        guard sets.count >= 3, sets[1].count > 15 else { return nil }
        var r = BitReader(nal: sets[1])
        r.skip(16)                                  // NAL header
        r.skip(4)
        let subLayers = Int(r.bits(3))
        r.skip(1)
        var ptl = [UInt8]()
        for _ in 0..<12 { ptl.append(UInt8(r.bits(8))) }
        var present = [(Bool, Bool)]()
        for _ in 0..<subLayers { present.append((r.bits(1) == 1, r.bits(1) == 1)) }
        if subLayers > 0 { r.skip(2 * (8 - subLayers)) }
        for p in present { if p.0 { r.skip(88) }; if p.1 { r.skip(8) } }
        _ = r.ue()
        let chroma = r.ue()
        if chroma == 3 { r.skip(1) }
        var w = Int(r.ue()), h = Int(r.ue())
        if r.bits(1) == 1 {
            let l = Int(r.ue()), rr = Int(r.ue()), t = Int(r.ue()), bb = Int(r.ue())
            let cx = chroma == 1 || chroma == 2 ? 2 : 1, cy = chroma == 1 ? 2 : 1
            w -= cx * (l + rr); h -= cy * (t + bb)
        }
        let luma = r.ue(), chromaDepth = r.ue()
        guard r.ok, w > 0, h > 0, w < 20000, h < 20000, chroma <= 3, luma < 8, chromaDepth < 8 else { return nil }
        // the name browsers want: profile, compatibility flags (bit-reversed), tier and level, then the constraint bytes
        let space = ["", "A", "B", "C"][Int(ptl[0] >> 6)]
        var compat = UInt32(ptl[1]) << 24 | UInt32(ptl[2]) << 16 | UInt32(ptl[3]) << 8 | UInt32(ptl[4])
        var rev: UInt32 = 0
        for _ in 0..<32 { rev = rev << 1 | (compat & 1); compat >>= 1 }
        var constraint = Array(ptl[5...10])
        while let last = constraint.last, last == 0 { constraint.removeLast() }
        var name = "hvc1.\(space)\(ptl[0] & 0x1f).\(String(rev, radix: 16)).\((ptl[0] >> 5) & 1 == 1 ? "H" : "L")\(ptl[11])"
        for c in constraint { name += "." + String(c, radix: 16) }
        return VideoTrack(codec: .h265, width: w, height: h, sets: Array(sets.prefix(3)), codecString: name, ptl: ptl,
                          chroma: UInt8(chroma), lumaDepth: UInt8(luma), chromaDepth: UInt8(chromaDepth))
    }

    // MARK: boxes

    private static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
    private static func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 255), UInt8(v & 255)] }
    private static func u64(_ v: UInt64) -> [UInt8] { u32(UInt32(v >> 32)) + u32(UInt32(v & 0xffff_ffff)) }
    private static func box(_ type: String, _ parts: [UInt8]...) -> [UInt8] {
        let body = parts.flatMap { $0 }
        return u32(UInt32(body.count + 8)) + Array(type.utf8) + body
    }
    private static func full(_ type: String, version: UInt8 = 0, flags: UInt32 = 0, _ parts: [UInt8]...) -> [UInt8] {
        let body = parts.flatMap { $0 }
        return u32(UInt32(body.count + 12)) + Array(type.utf8) + [version, UInt8(flags >> 16 & 255), UInt8(flags >> 8 & 255), UInt8(flags & 255)] + body
    }
    private static let matrix: [UInt8] = u32(0x10000) + u32(0) + u32(0) + u32(0) + u32(0x10000) + u32(0) + u32(0) + u32(0) + u32(0x4000_0000)

    /// The shape of one pixel (wide to high) when a picture is sent squeezed and meant to be shown wider or narrower than
    /// its pixel count: a recorder's half-width picture of a 16:9 camera (960×1080, 1280×1440), half of a 4:3 one
    /// (1280×1944), and the old analogue sizes (960×480 and 960×576 are 16:9; 704 and 720 wide by 480 or 576 are 4:3).
    /// Nil when the pixels are square, which is nearly always. A camera turned on its side (1080×1920) is left alone.
    public static func pixelShape(width w: Int, height h: Int) -> (wide: Int, high: Int)? {
        guard w > 0, h > 0 else { return nil }
        var shown: (Int, Int)?
        if w == 960, h == 480 || h == 576 { shown = (16, 9) }
        else if w == 704 || w == 720, h == 480 || h == 576 { shown = (4, 3) }
        else if w < h, w * 10 > h * 6 {
            let doubled = Double(2 * w) / Double(h)
            if abs(doubled - 16.0 / 9) < 0.03 { shown = (16, 9) } else if abs(doubled - 4.0 / 3) < 0.03 { shown = (4, 3) }
        }
        guard let (a, b) = shown else { return nil }
        var n = a * h, d = b * w, x = n, y = d
        while y != 0 { (x, y) = (y, x % y) }
        n /= x; d /= x
        return n == d ? nil : (n, d)
    }

    /// The header a browser needs once, before any pictures.
    public static func initSegment(_ t: VideoTrack) -> Data {
        var config: [UInt8]
        if t.codec == .h264 {
            let sps = [UInt8](t.sets[0]), pps = [UInt8](t.sets[1])
            config = box("avcC", [1, sps[1], sps[2], sps[3], 0xff, 0xe1], u16(sps.count), sps, [1], u16(pps.count), pps)
        } else {
            var body: [UInt8] = [1] + Array(t.ptl[0...11])
            body += [0xf0, 0x00, 0xfc, 0xfc | t.chroma, 0xf8 | t.lumaDepth, 0xf8 | t.chromaDepth, 0, 0, 0x0f, 3]
            for (i, type) in [UInt8(32), 33, 34].enumerated() {
                let s = [UInt8](t.sets[i])
                body += [0x80 | type] + u16(1) + u16(s.count) + s
            }
            config = box("hvcC", body)
        }
        // a squeezed picture says so twice, for the players that read one or the other: the pixel's shape beside the
        // codec's settings, and the width to show it at in the track's header
        var shownWidth = t.width
        if let px = pixelShape(width: t.width, height: t.height) {
            config += box("pasp", u32(UInt32(px.wide)), u32(UInt32(px.high)))
            shownWidth = (t.width * px.wide + px.high / 2) / px.high
        }
        let entry = box(t.codec == .h264 ? "avc1" : "hvc1",
                        [0, 0, 0, 0, 0, 0], u16(1), [UInt8](repeating: 0, count: 16), u16(t.width), u16(t.height),
                        u32(0x0048_0000), u32(0x0048_0000), u32(0), u16(1), [UInt8](repeating: 0, count: 32), u16(0x18), [0xff, 0xff], config)
        let stbl = box("stbl", full("stsd", u32(1), entry), full("stts", u32(0)), full("stsc", u32(0)), full("stsz", u32(0), u32(0)), full("stco", u32(0)))
        let minf = box("minf", full("vmhd", flags: 1, [0, 0, 0, 0, 0, 0, 0, 0]), box("dinf", full("dref", u32(1), full("url ", flags: 1))), stbl)
        let mdia = box("mdia", full("mdhd", u32(0), u32(0), u32(timescale), u32(0), [0x55, 0xc4, 0, 0]),
                       full("hdlr", u32(0), Array("vide".utf8), u32(0), u32(0), u32(0), Array("Camdwell\0".utf8)), minf)
        let trak = box("trak", full("tkhd", flags: 3, u32(0), u32(0), u32(1), u32(0), u32(0), u32(0), u32(0), [0, 0, 0, 0], [0, 0, 0, 0], matrix,
                                    u32(UInt32(shownWidth) << 16), u32(UInt32(t.height) << 16)), mdia)
        let mvhd = full("mvhd", u32(0), u32(0), u32(timescale), u32(0), u32(0x10000), [1, 0, 0, 0], u32(0), u32(0), matrix, [UInt8](repeating: 0, count: 24), u32(2))
        let moov = box("moov", mvhd, trak, box("mvex", full("trex", u32(1), u32(1), u32(0), u32(0), u32(0))))
        let ftyp = box("ftyp", Array("isom".utf8), u32(0x200), Array("isomiso6mp41".utf8), Array((t.codec == .h264 ? "avc1" : "hvc1").utf8))
        return Data(ftyp + moov)
    }

    // MARK: sound (AAC)

    /// The header for a sound-only stream of AAC, which browsers play as it is. Time is counted in samples.
    public static func audioInit(_ f: AudioFormat) -> Data {
        let asc = [UInt8](f.aacConfig)
        // the "elementary stream descriptor" that carries the AAC settings
        let dsi: [UInt8] = [0x05, UInt8(asc.count)] + asc
        let dcd: [UInt8] = [0x04, UInt8(13 + dsi.count), 0x40, 0x15, 0, 0, 0] + u32(0) + u32(0) + dsi
        let esd: [UInt8] = [0x03, UInt8(3 + dcd.count + 3), 0, 1, 0] + dcd + [0x06, 0x01, 0x02]
        let entry = box("mp4a", [0, 0, 0, 0, 0, 0], u16(1), u32(0), u32(0), u16(f.channels), u16(16), u16(0), u16(0), u32(UInt32(f.rate) << 16), full("esds", esd))
        let stbl = box("stbl", full("stsd", u32(1), entry), full("stts", u32(0)), full("stsc", u32(0)), full("stsz", u32(0), u32(0)), full("stco", u32(0)))
        let minf = box("minf", full("smhd", [0, 0, 0, 0]), box("dinf", full("dref", u32(1), full("url ", flags: 1))), stbl)
        let mdia = box("mdia", full("mdhd", u32(0), u32(0), u32(UInt32(f.rate)), u32(0), [0x55, 0xc4, 0, 0]),
                       full("hdlr", u32(0), Array("soun".utf8), u32(0), u32(0), u32(0), Array("Camdwell\0".utf8)), minf)
        let trak = box("trak", full("tkhd", flags: 3, u32(0), u32(0), u32(1), u32(0), u32(0), u32(0), u32(0), [0, 0, 0, 0], [1, 0, 0, 0], matrix, u32(0), u32(0)), mdia)
        let mvhd = full("mvhd", u32(0), u32(0), u32(UInt32(f.rate)), u32(0), u32(0x10000), [1, 0, 0, 0], u32(0), u32(0), matrix, [UInt8](repeating: 0, count: 24), u32(2))
        let moov = box("moov", mvhd, trak, box("mvex", full("trex", u32(1), u32(1), u32(1024), u32(0), u32(0))))
        let ftyp = box("ftyp", Array("isom".utf8), u32(0x200), Array("isomiso6mp41".utf8))
        return Data(ftyp + moov)
    }

    /// A handful of AAC frames in their envelope. Each frame is 1024 samples long; `time` is in samples.
    public static func audioFragment(sequence: UInt32, time: UInt64, frames: [Data]) -> Data {
        var size = 0
        for f in frames { size += f.count }
        func moof(_ offset: UInt32) -> [UInt8] {
            var sizes = [UInt8]()
            for f in frames { sizes += u32(UInt32(f.count)) }
            return box("moof", full("mfhd", u32(sequence)),
                       box("traf", full("tfhd", flags: 0x020008, u32(1), u32(1024)), full("tfdt", version: 1, u64(time)),
                           full("trun", flags: 0x000201, u32(UInt32(frames.count)), u32(offset), sizes)))
        }
        let head = moof(UInt32(moof(0).count + 8))
        var out = Data(capacity: head.count + 8 + size)
        out.append(contentsOf: head)
        out.append(contentsOf: u32(UInt32(size + 8)) + Array("mdat".utf8))
        for f in frames { out.append(f) }
        return out
    }

    /// One picture in its envelope. `time` and `duration` are in units of 1/90000 s.
    public static func fragment(sequence: UInt32, time: UInt64, duration: UInt32, nals: [Data], key: Bool) -> Data {
        var size = 0
        for n in nals { size += 4 + n.count }
        let flags: UInt32 = key ? 0x0200_0000 : 0x0101_0000
        // trun: data offset, then one sample with its duration, size and flags
        func moof(_ offset: UInt32) -> [UInt8] {
            box("moof", full("mfhd", u32(sequence)),
                box("traf", full("tfhd", flags: 0x020000, u32(1)), full("tfdt", version: 1, u64(time)),
                    full("trun", flags: 0x000701, u32(1), u32(offset), u32(duration), u32(UInt32(size)), u32(flags))))
        }
        let head = moof(UInt32(moof(0).count + 8))
        var out = Data(capacity: head.count + 8 + size)
        out.append(contentsOf: head)
        out.append(contentsOf: u32(UInt32(size + 8)) + Array("mdat".utf8))
        for n in nals { out.append(contentsOf: u32(UInt32(n.count))); out.append(n) }
        return out
    }
}

// MARK: recording files

/// A recording file is ordinary fragmented MP4: a header, then one self-contained piece per stretch of video (a
/// complete picture and what follows it, with the sound of the same stretch). Any player opens it, and a file cut
/// short by a power cut plays up to its last whole piece.
extension FMP4 {
    public struct Picture {
        public var nals: [Data]
        public var key: Bool
        /// How long it is shown, in units of 1/90000 s.
        public var duration: UInt32
        public init(nals: [Data], key: Bool, duration: UInt32) { self.nals = nals; self.key = key; self.duration = duration }
    }

    /// The name a sound format goes by inside an MP4 file.
    private static func soundEntry(_ f: AudioFormat) -> [UInt8] {
        let rate = UInt32(clamping: f.rate) & 0xffff, channels = min(max(f.channels, 1), 8)
        let head: [[UInt8]] = [[0, 0, 0, 0, 0, 0], u16(1), u32(0), u32(0), u16(channels), u16(16), u16(0), u16(0), u32(rate << 16)]
        switch f.kind {
        case .aac:
            let asc = [UInt8](f.aacConfig)
            let dsi: [UInt8] = [0x05, UInt8(asc.count)] + asc
            let dcd: [UInt8] = [0x04, UInt8(13 + dsi.count), 0x40, 0x15, 0, 0, 0] + u32(0) + u32(0) + dsi
            let esd: [UInt8] = [0x03, UInt8(3 + dcd.count + 3), 0, 2, 0] + dcd + [0x06, 0x01, 0x02]
            return box("mp4a", head.flatMap { $0 }, full("esds", esd))
        case .pcmu: return box("ulaw", head.flatMap { $0 })
        case .pcma: return box("alaw", head.flatMap { $0 })
        }
    }

    private static func videoEntry(_ t: VideoTrack) -> [UInt8] {
        var config: [UInt8]
        if t.codec == .h264 {
            let sps = [UInt8](t.sets[0]), pps = [UInt8](t.sets[1])
            // the High profiles carry four more bytes (picture format and depth: 4:2:0, 8 bits, as cameras send)
            let more: [UInt8] = [100, 110, 122, 144, 244].contains(sps[1]) ? [0xfc | 1, 0xf8, 0xf8, 0] : []
            config = box("avcC", [1, sps[1], sps[2], sps[3], 0xff, 0xe1], u16(sps.count), sps, [1], u16(pps.count), pps, more)
        } else {
            var body: [UInt8] = [1] + Array(t.ptl[0...11])
            body += [0xf0, 0x00, 0xfc, 0xfc | t.chroma, 0xf8 | t.lumaDepth, 0xf8 | t.chromaDepth, 0, 0, 0x0f, 3]
            for (i, type) in [UInt8(32), 33, 34].enumerated() {
                let s = [UInt8](t.sets[i])
                body += [0x80 | type] + u16(1) + u16(s.count) + s
            }
            config = box("hvcC", body)
        }
        return box(t.codec == .h264 ? "avc1" : "hvc1",
                   [0, 0, 0, 0, 0, 0], u16(1), [UInt8](repeating: 0, count: 16), u16(t.width), u16(t.height),
                   u32(0x0048_0000), u32(0x0048_0000), u32(0), u16(1), [UInt8](repeating: 0, count: 32), u16(0x18), [0xff, 0xff], config)
    }

    private static let emptyTables: [[UInt8]] = [full("stts", u32(0)), full("stsc", u32(0)), full("stsz", u32(0), u32(0)), full("stco", u32(0))]

    /// The start of a recording file. `sound` is nil for a camera that sends none.
    /// Sound time is counted in samples (the sound's own rate), picture time in 1/90000 s.
    public static func recordingHeader(_ t: VideoTrack, sound: AudioFormat?) -> Data {
        func trak(id: UInt32, handler: String, scale: UInt32, entry: [UInt8], media: [UInt8], volume: [UInt8], w: Int, h: Int) -> [UInt8] {
            let stbl = box("stbl", full("stsd", u32(1), entry), emptyTables.flatMap { $0 })
            let minf = box("minf", media, box("dinf", full("dref", u32(1), full("url ", flags: 1))), stbl)
            let mdia = box("mdia", full("mdhd", u32(0), u32(0), u32(scale), u32(0), [0x55, 0xc4, 0, 0]),
                           full("hdlr", u32(0), Array(handler.utf8), u32(0), u32(0), u32(0), Array("Camdwell\0".utf8)), minf)
            return box("trak", full("tkhd", flags: 3, u32(0), u32(0), u32(id), u32(0), u32(0), u32(0), u32(0), [0, 0, 0, 0], volume, matrix,
                                    u32(UInt32(w) << 16), u32(UInt32(h) << 16)), mdia)
        }
        var traks = trak(id: 1, handler: "vide", scale: timescale, entry: videoEntry(t), media: full("vmhd", flags: 1, [0, 0, 0, 0, 0, 0, 0, 0]),
                         volume: [0, 0, 0, 0], w: t.width, h: t.height)
        var trex = full("trex", u32(1), u32(1), u32(0), u32(0), u32(0))
        if let s = sound {
            traks += trak(id: 2, handler: "soun", scale: UInt32(clamping: max(s.rate, 1)), entry: soundEntry(s), media: full("smhd", [0, 0, 0, 0]),
                          volume: [1, 0, 0, 0], w: 0, h: 0)
            trex += full("trex", u32(2), u32(1), u32(0), u32(0), u32(0))
        }
        let mvhd = full("mvhd", u32(0), u32(0), u32(timescale), u32(0), u32(0x10000), [1, 0, 0, 0], u32(0), u32(0), matrix,
                        [UInt8](repeating: 0, count: 24), u32(sound == nil ? 2 : 3))
        let ftyp = box("ftyp", Array("isom".utf8), u32(0x200), Array("isomiso6mp41".utf8), Array((t.codec == .h264 ? "avc1" : "hvc1").utf8))
        return Data(ftyp + box("moov", mvhd, traks, box("mvex", trex)))
    }

    /// One piece of a recording: some pictures in order (the first of a file must be a complete one) and the sound
    /// of the same stretch. `videoTime` is in 1/90000 s and `soundTime` in samples, both counted from the start of
    /// the file. AAC sound comes as whole frames of 1024 samples; G.711 as bytes, one sample each.
    public static func recordingFragment(sequence: UInt32, videoTime: UInt64, pictures: [Picture],
                                         sound: AudioFormat? = nil, soundTime: UInt64 = 0, packets: [Data] = []) -> Data {
        var videoBytes = 0
        var sizes = [UInt32]()
        for p in pictures { let n = p.nals.reduce(0) { $0 + 4 + $1.count }; sizes.append(UInt32(n)); videoBytes += n }
        let soundBytes = packets.reduce(0) { $0 + $1.count }
        let withSound = sound != nil && soundBytes > 0
        func moof(_ offset: UInt32) -> [UInt8] {
            var entries = [UInt8]()
            for (i, p) in pictures.enumerated() { entries += u32(p.duration) + u32(sizes[i]) + u32(p.key ? 0x0200_0000 : 0x0101_0000) }
            var trafs = box("traf", full("tfhd", flags: 0x020000, u32(1)), full("tfdt", version: 1, u64(videoTime)),
                            full("trun", flags: 0x000701, u32(UInt32(pictures.count)), u32(offset), entries))
            if withSound, let s = sound {
                let at = u32(offset + UInt32(videoBytes))
                if s.kind == .aac {
                    var each = [UInt8]()
                    for f in packets { each += u32(UInt32(f.count)) }
                    trafs += box("traf", full("tfhd", flags: 0x020008, u32(2), u32(1024)), full("tfdt", version: 1, u64(soundTime)),
                                 full("trun", flags: 0x000201, u32(UInt32(packets.count)), at, each))
                } else {
                    // G.711: every byte is one sample of one tick, so nothing needs saying per sample
                    let frame = UInt32(min(max(s.channels, 1), 8))
                    trafs += box("traf", full("tfhd", flags: 0x020018, u32(2), u32(1), u32(frame)), full("tfdt", version: 1, u64(soundTime)),
                                 full("trun", flags: 0x000001, u32(UInt32(soundBytes) / frame), at))
                }
            }
            return box("moof", full("mfhd", u32(sequence)), trafs)
        }
        let head = moof(UInt32(moof(0).count + 8))
        var out = Data(capacity: head.count + 8 + videoBytes + soundBytes)
        out.append(contentsOf: head)
        out.append(contentsOf: u32(UInt32(videoBytes + (withSound ? soundBytes : 0) + 8)) + Array("mdat".utf8))
        for p in pictures { for n in p.nals { out.append(contentsOf: u32(UInt32(n.count))); out.append(n) } }
        if withSound { for f in packets { out.append(f) } }
        return out
    }
}
