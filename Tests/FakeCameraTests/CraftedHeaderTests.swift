import Foundation
import Testing
import CamKit

/// Picture headers no real camera sends. Each must be refused: none may stop the program.
struct CraftedHeaderTests {
    private struct Bits {
        private(set) var bits = [UInt8]()
        mutating func u(_ n: Int, _ v: UInt64) { for i in stride(from: n - 1, through: 0, by: -1) { bits.append(UInt8(v >> UInt64(i) & 1)) } }
        mutating func ue(_ v: UInt64) { let x = v + 1, n = 64 - x.leadingZeroBitCount; u(n - 1, 0); u(n, x) }
        /// The bytes as they travel, with the guard bytes a real encoder adds.
        func nal(_ header: [UInt8]) -> Data {
            var b = bits + [1]; while b.count % 8 != 0 { b.append(0) }
            var out = header, zeros = 0
            for i in stride(from: 0, to: b.count, by: 8) {
                let v = b[i..<i + 8].reduce(UInt8(0)) { $0 << 1 | $1 }
                if zeros >= 2, v <= 3 { out.append(3); zeros = 0 }
                out.append(v); zeros = v == 0 ? zeros + 1 : 0
            }
            return Data(out)
        }
    }
    private func h264(width: UInt64 = 39, height: UInt64 = 29, crop: [UInt64]) -> Data {
        var b = Bits()
        b.u(8, 66); b.u(8, 0xc0); b.u(8, 30)
        b.ue(0); b.ue(0); b.ue(2); b.ue(1); b.u(1, 0)
        b.ue(width); b.ue(height); b.u(1, 1); b.u(1, 1); b.u(1, 1)
        for c in crop { b.ue(c) }
        b.u(1, 0)
        return b.nal([0x67])
    }
    private func h265(chroma: UInt64, width: UInt64 = 640, height: UInt64 = 360, crop: [UInt64] = [0, 0, 0, 0]) -> Data {
        var b = Bits()
        b.u(4, 0); b.u(3, 0); b.u(1, 1)
        b.u(8, 1); b.u(32, 0x60000000); b.u(48, 0x900000000000); b.u(8, 93)
        b.ue(0); b.ue(chroma); if chroma == 3 { b.u(1, 0) }
        b.ue(width); b.ue(height); b.u(1, 1)
        for c in crop { b.ue(c) }
        b.ue(0); b.ue(0); b.ue(4); b.u(1, 1); b.ue(4); b.ue(0); b.ue(0)
        b.ue(0); b.ue(3); b.ue(0); b.ue(3); b.ue(0); b.ue(0)
        b.u(8, 0)
        return b.nal([0x42, 1])
    }
    @Test("H.264 headers with impossible sizes and edges")
    func avc() {
        let pps = Data([0x68, 0xce, 0x3c, 0x80])
        #expect(FMP4.track(.h264, [h264(crop: [0, 0, 0, 0]), pps]) != nil)        // the same header with true values is taken
        for big in [20_000, 0x3fff_ffff, 0xffff_fffe] as [UInt64] {
            for at in 0..<4 {
                var crop = [0, 0, 0, 0] as [UInt64]; crop[at] = big
                #expect(FMP4.track(.h264, [h264(crop: crop), pps]) == nil)
            }
            _ = FMP4.track(.h264, [h264(width: big, height: big, crop: [0, 0, 0, 0]), pps])
        }
    }
    @Test("H.265 headers with impossible colour kinds, sizes and edges")
    func hevc() {
        let clip = FakeClip.load(.h265, .main).sets
        func track(_ sps: Data) -> Bool { FMP4.track(.h265, [clip[0], sps, clip[2]]) != nil }
        #expect(track(h265(chroma: 1)))
        for kind in [4, 255, 256, 300, 0xffff_fffe] as [UInt64] { #expect(!track(h265(chroma: kind))) }
        for big in [20_000, 0x3fff_ffff, 0xffff_fffe] as [UInt64] {
            for at in 0..<4 { var crop = [0, 0, 0, 0] as [UInt64]; crop[at] = big; #expect(!track(h265(chroma: 1, crop: crop))) }
            _ = track(h265(chroma: 1, width: big, height: big))
        }
    }
}
