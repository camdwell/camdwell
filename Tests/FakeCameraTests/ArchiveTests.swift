import Foundation
import Testing
@testable import CamKit

/// The recordings a Synology Surveillance Station keeps, read as files. The fixture is a tiny archive made with FFmpeg
/// in the same shape: a folder per camera with its `cam_settings.conf`, a folder per half day, MP4 files named with
/// the moment they start. Garden has two H.265 files that follow straight on (6 s then 4 s); Living Room has one
/// H.264 file of 5 s.
@Suite("Recordings kept by another recorder")
struct ArchiveTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/archive").path

    @Test("a camera's folder is found by the camera's address")
    func folders() throws {
        let a = try #require(RecordedArchive(root: Self.root))
        #expect(a.folder(ip: "10.9.8.7") == "Garden")
        #expect(a.folder(ip: "10.9.8.8") == "Living Room")
        #expect(a.folder(ip: "10.9.8.9") == nil)
        // a camera reached through a relay has another address here: its folder is found by its name
        #expect(a.folder(ip: "192.168.1.26", name: "living  ROOM") == "Living Room")
        #expect(a.folder(ip: "192.168.1.26", name: "Nowhere") == nil)
        #expect(a.folder(ip: "10.9.8.7", name: "Living Room") == "Garden")       // an address that settles it comes first
        #expect(RecordedArchive(root: Self.root + "/nowhere") == nil)
    }

    @Test("files are listed in time order with the start their names give")
    func pieces() throws {
        let a = try #require(RecordedArchive(root: Self.root))
        let p = a.pieces("Garden")
        #expect(p.map { $0.start } == [1796036598.352, 1796036604.352])
        #expect(a.piece("Garden", at: 1796036600)?.start == 1796036598.352)
        #expect(a.piece("Garden", at: 1796036590) == nil)
        #expect(a.earliest("Living Room") == 1796038125.771)
    }

    @Test("an H.265 file gives its parameter sets, its pictures and which are complete ones")
    func hevc() throws {
        let a = try #require(RecordedArchive(root: Self.root))
        let f = try #require(MP4File(path: a.pieces("Garden")[0].path))
        #expect(f.codec == .h265)
        #expect(f.sets.count == 3)
        #expect(f.samples.count == 150)
        #expect(f.samples.filter { $0.key }.count == 6)
        #expect(abs(f.duration - 5.96) < 0.01)
        let track = try #require(FMP4.track(f.codec, f.sets))
        #expect(track.width == 320 && track.height == 180)
        // the complete picture at or before 2.5 s is the one at 2 s
        let i = try #require(f.keyIndex(atOrBefore: 2.5))
        #expect(abs(f.samples[i].t - 2.0) < 0.001)
        let nals = try #require(f.read(i))
        #expect(!nals.isEmpty)
        // a complete H.265 picture is an IDR or CRA slice, and no parameter set is among its parts
        let types = nals.map { Int(($0[$0.startIndex] >> 1) & 0x3f) }
        #expect(types.contains { (16...21).contains($0) })
        #expect(!types.contains { (32...35).contains($0) })
    }

    @Test("an H.264 file is read the same way")
    func avc() throws {
        let a = try #require(RecordedArchive(root: Self.root))
        let f = try #require(MP4File(path: a.pieces("Living Room")[0].path))
        #expect(f.codec == .h264)
        #expect(f.sets.count == 2)
        #expect(f.samples.count == 100)
        #expect(f.samples.filter { $0.key }.count == 5)
        let nals = try #require(f.read(0))
        #expect(nals.contains { $0[$0.startIndex] & 0x1f == 5 })
        #expect(!nals.contains { [7, 8, 9].contains(Int($0[$0.startIndex] & 0x1f)) })
        #expect(FMP4.track(f.codec, f.sets)?.width == 320)
    }

    @Test("playing runs from a complete picture, on through the next file, and stops where the recording ends")
    func cursor() throws {
        let a = try #require(RecordedArchive(root: Self.root))
        let start = 1796036598.352
        let c = try #require(ArchiveCursor(a, folder: "Garden", at: start + 4.5))
        #expect(c.key)
        #expect(abs(c.t - (start + 4.0)) < 0.001)
        var n = 1, last = c.t, backwards = false
        while c.advance() { n += 1; if c.t < last { backwards = true }; last = c.t; #expect(c.read() != nil) }
        // 50 pictures left in the first file (4 s to 6 s), then all 100 of the second
        #expect(n == 150)
        #expect(!backwards)
        #expect(abs(last - (start + 6.0 + 3.96)) < 0.01)
    }

    @Test("the sound kept with a recording is read: G.711 grouped into packets, AAC frame by frame")
    func sound() throws {
        let a = try #require(RecordedArchive(root: Self.root))
        let g = try #require(MP4File(path: a.pieces("Garden")[0].path))
        #expect(g.sound == AudioFormat(kind: .pcmu, rate: 8000, channels: 1))
        // six seconds at 8000 samples a second, in packets of at most 800 bytes, none missing
        #expect(g.packets.reduce(0) { $0 + $1.size } == 48000)
        #expect(g.packets.count >= 60 && g.packets.count <= 600)
        #expect(g.packet(0)?.count == g.packets[0].size)
        let l = try #require(MP4File(path: a.pieces("Living Room")[0].path))
        #expect(l.sound == AudioFormat(kind: .aac, rate: 16000, channels: 1))
        #expect(l.packets.count >= 78 && l.packets.count <= 82)          // 1024 samples a frame at 16 kHz for 5 s
        #expect((l.packet(3)?.count ?? 0) > 0)
    }

    @Test("sound is handed out as it falls due, and runs on into the next file")
    func soundCursor() throws {
        let a = try #require(RecordedArchive(root: Self.root))
        let start = 1796036598.352
        let s = try #require(ArchiveSound(a, folder: "Garden", at: start + 5.0))
        #expect(s.format.kind == .pcmu)
        // nothing is due before the moment asked for; one second later, one second of sound
        #expect(s.next(until: start + 4.9).isEmpty)
        let first = s.next(until: start + 5.95).reduce(0) { $0 + $1.count }
        #expect(first >= 7000 && first <= 8200)
        // across the join: the rest of the first file and all four seconds of the second
        var rest = 0
        for _ in 0..<50 { let b = s.next(until: start + 60); if b.isEmpty { break }; rest += b.reduce(0) { $0 + $1.count } }
        #expect(first + rest >= 39000 && first + rest <= 40100)           // one second of the first file and four of the next
        #expect(ArchiveSound(a, folder: "Garden", at: start - 60) == nil)
    }

    @Test("pictures stamped at a nominal rate are stretched to the file's real length; true ones are left alone")
    func stretch() throws {
        let a = try #require(RecordedArchive(root: Self.root))
        let path = a.pieces("Garden")[0].path
        // the fixture is true to time (pictures and sound both run six seconds): nothing changes, whatever span is claimed nearby
        #expect(abs(try #require(MP4File(path: path)).duration - 5.96) < 0.01)
        #expect(abs(try #require(MP4File(path: path, span: 6.0)).duration - 5.96) < 0.01)
        // a copy with its sound track hidden and a real span of nine seconds: the pictures spread over the nine
        var d = try Data(contentsOf: URL(fileURLWithPath: path))
        let soun = try #require(d.range(of: Data("soun".utf8)))
        d.replaceSubrange(soun, with: Data("xxxx".utf8))
        let p = NSTemporaryDirectory() + "camdwell-stretch-\(UInt32.random(in: 0...UInt32.max)).mp4"
        try d.write(to: URL(fileURLWithPath: p))
        defer { try? FileManager.default.removeItem(atPath: p) }
        let plain = try #require(MP4File(path: p))
        #expect(plain.sound == nil && abs(plain.duration - 5.96) < 0.01)
        let long = try #require(MP4File(path: p, span: 9.0))
        #expect(abs(long.duration - 9.0) < 0.01)
        #expect(long.samples.count == 150)
        let i = try #require(long.keyIndex(atOrBefore: 4.6))            // the picture stamped 3 s is really at 4.53 s
        #expect(abs(long.samples[i].t - 3.0 * 9.0 / 5.96) < 0.01)
    }

    @Test("an AAC frame stored with an ADTS header in front is handed out bare; a bare one is left alone")
    func adts() {
        // a header as a Surveillance Station writes it (16 kHz, one channel, no checksum) in front of 256 bytes of frame
        let frame = Data((0..<256).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        let total = frame.count + 7
        let head = Data([0xff, 0xf1, 0x60, 0x40 | UInt8(total >> 11 & 3), UInt8(total >> 3 & 0xff), UInt8(total & 7) << 5 | 0x1f, 0xfc])
        #expect(MP4File.bareAAC(head + frame) == frame)
        #expect(MP4File.bareAAC(frame) == frame)
        // bytes that only look like the mark, with a length that is not this packet's, are not a header
        var odd = head + frame; odd[4] = 0x7f
        #expect(MP4File.bareAAC(odd) == odd)
        // with a checksum the header is two bytes longer
        let total9 = frame.count + 9
        let head9 = Data([0xff, 0xf0, 0x60, 0x40 | UInt8(total9 >> 11 & 3), UInt8(total9 >> 3 & 0xff), UInt8(total9 & 7) << 5 | 0x1f, 0xfc, 0, 0])
        #expect(MP4File.bareAAC(head9 + frame) == frame)
    }

    @Test("a moment with nothing recorded gives nothing")
    func gaps() throws {
        let a = try #require(RecordedArchive(root: Self.root))
        #expect(ArchiveCursor(a, folder: "Garden", at: 1796036598.352 - 60) == nil)       // before the first file
        #expect(ArchiveCursor(a, folder: "Garden", at: 1796036604.352 + 3600) == nil)     // long after the last
        #expect(ArchiveCursor(a, folder: "Nobody", at: 1796036600) == nil)
    }

    @Test("a file that is not a recording is refused, not misread")
    func rubbish() throws {
        let p = NSTemporaryDirectory() + "camdwell-not-a-video-\(UInt32.random(in: 0...UInt32.max)).mp4"
        try Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: URL(fileURLWithPath: p))
        defer { try? FileManager.default.removeItem(atPath: p) }
        #expect(MP4File(path: p) == nil)
        #expect(MP4File(path: p + ".missing") == nil)
    }
}
