import Foundation

// Synthetic media for the fake camera. The video is four tiny clips made once with the stock ffmpeg test pattern
// (see Fixtures/media/README.md for the exact commands): H.264 and H.265, each as a "main" (640x360) and a "sub"
// (320x180) stream, 10 frames a second with a keyframe every second. Sound is generated here (G.711) or read from
// a three-second AAC tone.

enum FakeCodec: String, Codable { case h264, h265 }
enum FakeAudio: String, Codable { case none, pcma, pcmu, aac }
/// `person` is a longer clip for the built-in detector: a plain grey view for 720 frames, then a photograph of a man
/// that steps across it (see Fixtures/media/README.md). H.264 only.
enum FakeQuality: String, Codable { case main, sub, person }

struct FakeClip {
    let codec: FakeCodec
    let width: Int, height: Int
    /// Access units in order; each is its NAL units without start codes.
    let frames: [[Data]]
    /// H.264: SPS, PPS. H.265: VPS, SPS, PPS.
    let sets: [Data]

    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")

    private static var cache = [String: FakeClip]()
    private static let lock = NSLock()

    static func load(_ codec: FakeCodec, _ q: FakeQuality) -> FakeClip {
        let name = "\(codec.rawValue)_\(q.rawValue).\(codec.rawValue)"
        lock.lock(); defer { lock.unlock() }
        if let c = cache[name] { return c }
        let d = (try? Data(contentsOf: fixtures.appendingPathComponent("media/" + name))) ?? Data()
        precondition(!d.isEmpty, "missing media fixture \(name)")
        let nals = splitAnnexB(d)
        var frames = [[Data]](), cur = [Data](), sets = [UInt8: Data]()
        for n in nals {
            cur.append(n)
            let vcl: Bool
            if codec == .h264 {
                let t = n[n.startIndex] & 0x1f
                if t == 7 || t == 8 { sets[t] = sets[t] ?? n }
                vcl = t >= 1 && t <= 5
            } else {
                let t = (n[n.startIndex] >> 1) & 0x3f
                if t >= 32 && t <= 34 { sets[t] = sets[t] ?? n }
                vcl = t <= 31
            }
            if vcl { frames.append(cur); cur = [] }
        }
        let order: [UInt8] = codec == .h264 ? [7, 8] : [32, 33, 34]
        let clip = FakeClip(codec: codec, width: q == .sub ? 320 : 640, height: q == .sub ? 180 : 360, frames: frames, sets: order.compactMap { sets[$0] })
        cache[name] = clip
        return clip
    }

    static func splitAnnexB(_ d: Data) -> [Data] {
        let b = [UInt8](d)
        var out = [Data](), start = -1, i = 0
        while i + 3 <= b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                if start >= 0 {
                    var end = i
                    while end > start, b[end - 1] == 0 { end -= 1 }
                    if end > start { out.append(Data(b[start..<end])) }
                }
                start = i + 3
                i += 3
            } else { i += 1 }
        }
        if start >= 0, start < b.count { out.append(Data(b[start...])) }
        return out
    }

    /// H.265 main clip only: its SPS with 12 pictures a second named in place of 10, and nothing else altered.
    var otherRate: Data {
        var d = sets[1]
        precondition(codec == .h265 && Array(d.suffix(2)) == [0x14, 0x10], "not the clip this was worked out for")
        d[d.endIndex - 2] = 0x18
        return d
    }

    /// The parameter sets as an SDP would carry them.
    var spropH264: String { sets.map { $0.base64EncodedString() }.joined(separator: ",") }
    var vps64: String { sets.count == 3 ? sets[0].base64EncodedString() : "" }
    var sps64: String { (codec == .h264 ? sets[0] : sets[1]).base64EncodedString() }
    var pps64: String { (codec == .h264 ? sets[1] : sets[2]).base64EncodedString() }
}

/// Three seconds of an AAC-LC tone (16 kHz, mono) as bare frames, with the ADTS header each one came with.
struct FakeAAC {
    let frames: [(bare: Data, adts: Data)]
    static let shared: FakeAAC = {
        let d = [UInt8]((try? Data(contentsOf: FakeClip.fixtures.appendingPathComponent("media/aac_16k_mono.aac"))) ?? Data())
        var out = [(Data, Data)](), i = 0
        while i + 7 <= d.count, d[i] == 0xff, d[i + 1] & 0xf0 == 0xf0 {
            let len = Int(d[i + 3] & 3) << 11 | Int(d[i + 4]) << 3 | Int(d[i + 5]) >> 5
            let head = d[i + 1] & 1 == 1 ? 7 : 9
            guard len > head, i + len <= d.count else { break }
            out.append((Data(d[(i + head)..<(i + len)]), Data(d[i..<(i + len)])))
            i += len
        }
        precondition(!out.isEmpty, "missing AAC fixture")
        return FakeAAC(frames: out)
    }()
}

/// Turns NAL units into RTP packets (RFC 6184 for H.264, RFC 7798 for H.265).
struct RTPPacker {
    enum Mode: String, Codable { case fragmenting, aggregating }
    var payloadType: UInt8
    var ssrc: UInt32 = .random(in: 1...UInt32.max)
    var seq: UInt16 = .random(in: 0...60000)
    var mtu = 1200

    private mutating func packet(_ payload: [UInt8], ts: UInt32, marker: Bool) -> Data {
        var p: [UInt8] = [0x80, (marker ? 0x80 : 0) | payloadType, UInt8(seq >> 8), UInt8(seq & 0xff),
                          UInt8(truncatingIfNeeded: ts >> 24), UInt8(truncatingIfNeeded: ts >> 16), UInt8(truncatingIfNeeded: ts >> 8), UInt8(truncatingIfNeeded: ts),
                          UInt8(truncatingIfNeeded: ssrc >> 24), UInt8(truncatingIfNeeded: ssrc >> 16), UInt8(truncatingIfNeeded: ssrc >> 8), UInt8(truncatingIfNeeded: ssrc)]
        p.append(contentsOf: payload)
        seq &+= 1
        return Data(p)
    }

    /// One access unit as RTP packets; the last one carries the marker bit.
    mutating func video(_ nals: [Data], codec: FakeCodec, ts: UInt32, mode: Mode = .fragmenting) -> [Data] {
        var payloads = [[UInt8]]()
        var small = [[UInt8]]()               // parameter sets waiting to be sent together (aggregating mode)
        func isParam(_ n: [UInt8]) -> Bool {
            codec == .h264 ? [7, 8].contains(n[0] & 0x1f) : (32...34).contains((n[0] >> 1) & 0x3f)
        }
        func flushSmall() {
            guard !small.isEmpty else { return }
            if small.count == 1 { payloads.append(small[0]) } else {
                var agg: [UInt8] = codec == .h264 ? [(small[0][0] & 0x60) | 24] : [48 << 1, 1]
                for n in small { agg.append(UInt8(n.count >> 8)); agg.append(UInt8(n.count & 0xff)); agg.append(contentsOf: n) }
                payloads.append(agg)
            }
            small = []
        }
        for d in nals {
            let n = [UInt8](d)
            if mode == .aggregating, isParam(n) { small.append(n); continue }
            flushSmall()
            if n.count <= mtu { payloads.append(n); continue }
            let head = codec == .h264 ? 1 : 2
            var off = head
            while off < n.count {
                let take = min(mtu, n.count - off)
                let s: UInt8 = off == head ? 0x80 : 0, e: UInt8 = off + take == n.count ? 0x40 : 0
                var p: [UInt8]
                if codec == .h264 { p = [(n[0] & 0xe0) | 28, s | e | (n[0] & 0x1f)] }
                else { p = [(n[0] & 0x81) | (49 << 1), n[1], s | e | ((n[0] >> 1) & 0x3f)] }
                p.append(contentsOf: n[off..<(off + take)])
                payloads.append(p)
                off += take
            }
        }
        flushSmall()
        return payloads.enumerated().map { packet($1, ts: ts, marker: $0 == payloads.count - 1) }
    }

    /// One packet of G.711 (160 samples, 20 ms).
    mutating func g711(alaw: Bool, ts: UInt32) -> Data {
        // a quiet 400 Hz tone rather than silence, so a decoder has something to chew on
        let tone: [UInt8] = (0..<160).map { i in
            let base: UInt8 = alaw ? 0xd5 : 0xff
            return (i / 10) % 2 == 0 ? base : base ^ 0x0a
        }
        return packet(tone, ts: ts, marker: false)
    }

    /// One AAC frame the "AAC-hbr" way (RFC 3640): a 16-bit length-of-headers, one 16-bit header, the frame.
    mutating func aac(_ frame: Data, ts: UInt32) -> Data {
        var p: [UInt8] = [0, 16, UInt8((frame.count << 3) >> 8), UInt8((frame.count << 3) & 0xff)]
        p.append(contentsOf: frame)
        return packet(p, ts: ts, marker: true)
    }
}

func interleaved(_ channel: UInt8, _ packet: Data) -> Data {
    var d = Data([0x24, channel, UInt8(packet.count >> 8), UInt8(packet.count & 0xff)])
    d.append(packet)
    return d
}
