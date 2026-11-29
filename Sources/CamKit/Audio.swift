import Foundation

/// The sound a camera sends beside its video. Cameras overwhelmingly use one of three: G.711 in its two flavours
/// (telephone-quality, uncompressed enough to decode in a few lines) or AAC.
public struct AudioFormat: Equatable {
    public enum Kind: UInt8 { case pcmu = 0, pcma = 1, aac = 2 }
    public var kind: Kind
    public var rate: Int
    public var channels: Int

    public init(kind: Kind, rate: Int, channels: Int) { self.kind = kind; self.rate = rate; self.channels = channels }

    /// What a browser needs to be told before it will play AAC: the two-byte "AudioSpecificConfig" for AAC-LC.
    public var aacConfig: Data {
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let ri = rates.firstIndex(of: rate) ?? 8
        let v = UInt16(2) << 11 | UInt16(ri) << 7 | UInt16(min(max(channels, 1), 7)) << 3
        return Data([UInt8(v >> 8), UInt8(v & 0xff)])
    }
}

/// G.711 to ordinary 16-bit samples.
public enum G711 {
    private static let ulaw: [Int16] = (0..<256).map { i in
        let u = ~UInt8(i)
        let t = (Int(u & 0x0f) << 3) + 0x84
        let s = t << Int((u & 0x70) >> 4)
        return Int16(truncatingIfNeeded: (u & 0x80) != 0 ? 0x84 - s : s - 0x84)
    }
    private static let alaw: [Int16] = (0..<256).map { i in
        let a = UInt8(i) ^ 0x55
        var t = Int(a & 0x0f) << 4
        let seg = Int(a & 0x70) >> 4
        switch seg {
        case 0: t += 8
        case 1: t += 0x108
        default: t += 0x108; t <<= seg - 1
        }
        return Int16(truncatingIfNeeded: (a & 0x80) != 0 ? t : -t)
    }

    /// Little-endian 16-bit samples, ready to hand to a browser or an audio device.
    public static func pcm(_ d: Data, alaw a: Bool) -> Data {
        let table = a ? alaw : ulaw
        var out = Data(count: d.count * 2)
        out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            var i = 0
            for b in d {
                let s = table[Int(b)]
                o[i] = UInt8(truncatingIfNeeded: s); o[i + 1] = UInt8(truncatingIfNeeded: s >> 8)
                i += 2
            }
        }
        return out
    }
}
