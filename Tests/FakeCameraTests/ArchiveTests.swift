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
