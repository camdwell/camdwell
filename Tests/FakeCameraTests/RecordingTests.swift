import Foundation
import Testing
@testable import CamKit

/// The recorder itself: what reaches the disk, what happens when the disk is full, slow, gone or cut off mid-frame,
/// when the clock jumps, and when many things happen at once. Every test records into a folder of its own with a
/// clock it controls, and looks at what is really on disk afterwards.
@Suite("The recorder")
struct RecordingTests {

    /// A clock the test moves, and switches the recorder's file operations can be made to trip over.
    final class Rig: @unchecked Sendable {
        let dir: URL
        private let lock = NSLock()
        private var now: Double
        private var failing = Set<String>()
        private var held = false
        private let gate = NSCondition()
        var days = 3.0

        init(start: Double = 1_800_000_000) {
            now = start
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("camdwell-rectest-\(UUID().uuidString)", isDirectory: true)
        }

        var time: Double { lock.lock(); defer { lock.unlock() }; return now }
        func advance(_ s: Double) { lock.lock(); now += s; lock.unlock() }
        func fail(_ ops: String...) { lock.lock(); failing = Set(ops); lock.unlock() }
        func hold() { gate.lock(); held = true; gate.unlock() }
        func release() { gate.lock(); held = false; gate.broadcast(); gate.unlock() }

        func recorder(usedBefore: Bool = false) -> Recording {
            let r = Recording(folder: dir, usedBefore: usedBefore, days: { [self] in days }, clock: { [self] in time }, housekeeping: false)
            r.fault = { [self] _, op in
                gate.lock(); while held { gate.wait() }; gate.unlock()
                lock.lock(); let bad = failing.contains(op); lock.unlock()
                if bad { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) }
            }
            return r
        }

        func files(_ id: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(id).path)) ?? []).sorted() }
        func clean() { try? FileManager.default.removeItem(at: dir) }
    }

    static let sets = [Data([0x67, 1, 2, 3]), Data([0x68, 4, 5])]

    /// A frame whose bytes say which one it is, so what is read back can be checked exactly.
    static func frame(_ n: Int, size: Int = 200) -> [Data] {
        var d = Data(count: size)
        d[0] = 0x65
        for i in 1..<size { d[i] = UInt8(truncatingIfNeeded: n &* 31 &+ i) }
        return [d]
    }

    /// Records `count` frames a tenth of a second apart, a complete picture every tenth frame.
    static func feed(_ r: Recording, _ rig: Rig, _ id: String = "cam", from: Int = 0, count: Int) {
        for n in from..<(from + count) {
            r.append(id, frame(n), key: n % 10 == 0)
            rig.advance(0.1)
        }
    }

    /// Every frame from a moment on, in order, as a player would walk them.
    static func walk(_ r: Recording, _ id: String, from t: Double) -> [(Recording.Frame, [Data]?)] {
        var out = [(Recording.Frame, [Data]?)]()
        var f = r.keyframe(id, atOrBefore: t)
        while let g = f { out.append((g, r.read(id, g))); f = r.next(id, after: g) }
        return out
    }

    @Test("the stretches recorded are told apart: a break inside a piece and a break between pieces both show")
    func stretches() throws {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        let a = rig.time
        Self.feed(r, rig, count: 100)                 // ten seconds
        rig.advance(30)                               // away for half a minute, in the same piece
        let b = rig.time
        Self.feed(r, rig, from: 100, count: 100)
        rig.advance(3600)                             // and for an hour
        let c = rig.time
        Self.feed(r, rig, from: 200, count: 100)
        r.drain()
        for _ in 0..<2 {                              // read from the files the first time, remembered the second
            let s = r.spans("cam", from: a - 1, to: rig.time + 1)
            try #require(s.count == 3)
            #expect(abs(s[0].start - a) < 0.2 && abs(s[0].end - (a + 10)) < 0.3)
            #expect(abs(s[1].start - b) < 0.2 && abs(s[1].end - (b + 10)) < 0.3)
            #expect(abs(s[2].start - c) < 0.2 && abs(s[2].end - (c + 10)) < 0.3)
        }
        #expect(r.spans("cam", from: c - 5, to: rig.time + 1).count == 1)
        #expect(r.spans("cam", from: a - 100, to: a - 1).isEmpty)
        #expect(r.spans("nobody", from: 0, to: rig.time + 1).isEmpty)
        // as rows: the same stretches, cut where a ten-minute piece on disk ends, each with a share of its piece's size
        let s = r.spans("cam", from: a - 1, to: rig.time + 1), p = r.pieces("cam", from: a - 1, to: rig.time + 1)
        #expect(p.count >= 3 && p.count <= 6 && p.first?.start == s.first?.start && p.last?.end == s.last?.end)
        #expect(abs(p.reduce(0) { $0 + $1.end - $1.start } - s.reduce(0) { $0 + $1.end - $1.start }) < 0.001)
        #expect(p.allSatisfy { $0.end > $0.start && $0.bytes > 0 && Int($0.start / 600) == Int(($0.end - 0.0001) / 600) })
        #expect(zip(p, p.dropFirst()).allSatisfy { $0.end <= $1.start })
        #expect(r.pieces("cam", from: a - 100, to: a - 1).isEmpty && r.pieces("nobody", from: 0, to: rig.time + 1).isEmpty)
    }

    @Test("what goes in comes back out, frame for frame")
    func roundTrip() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        let start = rig.time
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 100)
        r.drain()
        let got = Self.walk(r, "cam", from: start)
        #expect(got.count == 100)
        for (n, g) in got.enumerated() {
            #expect(g.1 == Self.frame(n))
            #expect(g.0.key == (n % 10 == 0))
        }
        #expect(r.paramSet("cam", got[0].0.pv)?.1 == Self.sets)
        #expect(r.health().first?.errors == 0)
        #expect(r.notice == "")
        #expect(r.bytesOnDisk > 20_000)
    }

    @Test("a viewer's reader keeps the piece it is in open: one opening for a piece, not one for every picture")
    func readerKeepsItsFileOpen() throws {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        let start = rig.time
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 50)
        rig.advance(Recording.chunkLen)                                      // on into the next piece
        Self.feed(r, rig, from: 50, count: 50)
        r.drain()
        // frame for frame what the plain way of reading gives, across the join between two pieces
        var frames = [Recording.Frame]()
        var f = r.keyframe("cam", atOrBefore: start)
        while let g = f { frames.append(g); f = r.next("cam", after: g) }
        #expect(frames.count == 100 && Set(frames.map { $0.chunk }).count == 2)
        let reader = r.frameReader("cam")
        for (n, g) in frames.enumerated() { #expect(reader.read(g) == Self.frame(n)) }
        // going back to an earlier piece opens that one again
        #expect(reader.read(frames[3]) == Self.frame(3))
        // The first piece's name is taken off the disk. Reading that opens the file for every picture finds nothing;
        // the reader, which has it open, goes on to its end.
        let first = rig.dir.appendingPathComponent("cam/\(frames[0].chunk).bin")
        try FileManager.default.removeItem(at: first)
        #expect(r.read("cam", frames[4]) == nil)
        for n in 4..<50 { #expect(reader.read(frames[n]) == Self.frame(n)) }
        // a piece that is not there when it is first asked for gives nothing, and the reader carries on with one that is
        let late = r.frameReader("cam")
        #expect(late.read(frames[10]) == nil)
        #expect(late.read(frames[60]) == Self.frame(60))
        #expect(late.read(frames[10]) == nil)
        // a camera that was never recorded
        #expect(r.frameReader("nobody").read(frames[60]) == nil)
    }

    @Test("nothing is kept until a complete picture arrives, and nothing without the camera's settings")
    func startsOnAKey() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.append("cam", Self.frame(0), key: true)                 // settings not known yet
        r.params("cam", .h264, Self.sets)
        r.append("cam", Self.frame(1), key: false)
        r.append("cam", Self.frame(2), key: true)
        r.append("cam", Self.frame(3), key: false)
        r.drain()
        let got = Self.walk(r, "cam", from: rig.time + 1)
        #expect(got.map { $0.1 } == [Self.frame(2), Self.frame(3)])
    }

    @Test("a new piece starts every ten minutes, on a complete picture, and playing runs across the join")
    func rollover() {
        let rig = Rig(start: 1_800_000_000 - 3); defer { rig.clean() }      // three seconds before a ten-minute mark
        let r = rig.recorder()
        let start = rig.time
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 60)
        r.drain()
        #expect(rig.files("cam").filter { $0.hasSuffix(".bin") }.count == 2)
        let got = Self.walk(r, "cam", from: start)
        #expect(got.count == 60)
        #expect(Set(got.map { $0.0.chunk }).count == 2)
        #expect(got.first { $0.0.chunk != got[0].0.chunk }?.0.key == true)
        #expect(got.allSatisfy { $0.1 != nil })
    }

    @Test("a second start carries on where the first stopped")
    func resume() {
        let rig = Rig(); defer { rig.clean() }
        let start = rig.time
        do {
            let r = rig.recorder()
            r.params("cam", .h264, Self.sets)
            Self.feed(r, rig, count: 30)
            r.drain()
        }
        let r = rig.recorder(usedBefore: true)
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, from: 30, count: 30)
        r.drain()
        let got = Self.walk(r, "cam", from: start)
        #expect(got.count == 60)
        #expect(got.enumerated().allSatisfy { $0.element.1 == Self.frame($0.offset) })
        #expect(rig.files("cam").filter { $0.hasSuffix(".bin") }.count == 1)
    }

    @Test("a frame cut off by a crash is never played, and recording carries on after it")
    func tornTail() throws {
        let rig = Rig(); defer { rig.clean() }
        let start = rig.time
        do {
            let r = rig.recorder()
            r.params("cam", .h264, Self.sets)
            Self.feed(r, rig, count: 25)
            r.drain()
        }
        // the power went: the video file lost the end of its last frame, and the index gained half a record
        let bin = rig.dir.appendingPathComponent("cam/\(Int32(start / 600)).bin"), idx = bin.deletingPathExtension().appendingPathExtension("idx")
        let h = try FileHandle(forWritingTo: bin)
        try h.truncate(atOffset: try h.seekToEnd() - 50); try h.close()
        let i = try FileHandle(forWritingTo: idx)
        try i.seekToEnd(); try i.write(contentsOf: Data([1, 2, 3, 4, 5, 6, 7])); try i.close()

        let r = rig.recorder(usedBefore: true)
        r.params("cam", .h264, Self.sets)
        #expect(Self.walk(r, "cam", from: rig.time).allSatisfy { $0.1 != nil })
        Self.feed(r, rig, from: 30, count: 20)
        r.drain()
        let got = Self.walk(r, "cam", from: start)
        #expect(got.count == 24 + 20)
        #expect(got.allSatisfy { $0.1 != nil })
        #expect(got.last?.1 == Self.frame(49))
        // both files end exactly where the last whole frame ends
        let last = try #require(got.last?.0)
        #expect(try FileHandle(forReadingFrom: bin).seekToEnd() == UInt64(last.off) + UInt64(last.size))
        #expect(try FileHandle(forReadingFrom: idx).seekToEnd() == UInt64(44 * 19))
    }

    @Test("an index of rubbish plays nothing and breaks nothing")
    func rubbishIndex() throws {
        let rig = Rig(); defer { rig.clean() }
        let start = rig.time
        do {
            let r = rig.recorder()
            r.params("cam", .h264, Self.sets)
            Self.feed(r, rig, count: 10)
            r.drain()
        }
        var junk = Data(count: 19 * 40)
        for k in junk.indices { junk[k] = UInt8.random(in: 0...255) }
        try junk.write(to: rig.dir.appendingPathComponent("cam/\(Int32(start / 600)).idx"))
        let r = rig.recorder(usedBefore: true)
        r.params("cam", .h264, Self.sets)
        #expect(Self.walk(r, "cam", from: rig.time).allSatisfy { $0.1 != nil })
        Self.feed(r, rig, from: 10, count: 10)
        r.drain()
        #expect(Self.walk(r, "cam", from: rig.time).allSatisfy { $0.1 != nil })
    }

    @Test("a full disk is counted and said out loud, and recording picks up when there is room again")
    func diskFull() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        let start = rig.time
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        rig.fail("write")
        Self.feed(r, rig, from: 20, count: 20)
        r.drain()
        let h = r.health().first
        #expect((h?.errors ?? 0) >= 1)
        #expect(h?.lastError == "the disk is full")
        #expect(r.notice.contains("could not save"))
        #expect(r.available)
        rig.fail()
        Self.feed(r, rig, from: 40, count: 20)
        r.drain()
        let got = Self.walk(r, "cam", from: start)
        #expect(got.allSatisfy { $0.1 != nil })
        #expect(got.count == 40)                                   // the twenty that could not be written are a gap, not rubbish
        #expect(got.last?.1 == Self.frame(59))
        // the notice goes once the trouble is a minute and a half old
        rig.advance(120)
        r.housekeepNow()
        #expect(r.notice == "")
    }

    @Test("an index that cannot be written does not leave a frame behind that only memory knows about")
    func indexFails() {
        let rig = Rig(); defer { rig.clean() }
        let start = rig.time
        do {
            let r = rig.recorder()
            r.params("cam", .h264, Self.sets)
            Self.feed(r, rig, count: 10)
            r.drain()
            rig.fail("index")
            Self.feed(r, rig, from: 10, count: 5)
            r.drain()
            #expect(Self.walk(r, "cam", from: start).count == 10)
            rig.fail()
        }
        let r = rig.recorder(usedBefore: true)
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, from: 20, count: 10)
        r.drain()
        let got = Self.walk(r, "cam", from: start)
        #expect(got.count == 20)
        #expect(got.allSatisfy { $0.1 != nil })
    }

    @Test("a disk that stops answering costs recorded video, never the camera: frames are handed over at once and let go when too many wait")
    func hungDisk() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.buffer = 200_000
        let start = rig.time
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        rig.hold()
        let big = (20..<2020).map { Self.frame($0, size: 1000) }
        let began = Date()
        for n in 20..<2020 { r.append("cam", big[n - 20], key: n % 10 == 0); rig.advance(0.1) }
        r.appendAudio("cam", AudioFormat(kind: .pcmu, rate: 8000, channels: 1), Data(count: 160))
        #expect(Date().timeIntervalSince(began) < 2)               // two thousand frames into a dead disk, without waiting for it
        #expect((r.health().first?.dropped ?? 0) > 1500)
        #expect(r.notice.contains("too slow or not answering"))
        rig.release()
        r.drain()
        Self.feed(r, rig, from: 2020, count: 30)
        r.drain()
        let got = Self.walk(r, "cam", from: start)
        #expect(got.allSatisfy { $0.1 != nil })
        #expect(got.last?.1 == Self.frame(2049))
        // after the gap it starts again on a complete picture
        let firstAfter = got.first { g in g.1 == Self.frame(2020) }
        #expect(firstAfter?.0.key == true)
    }

    @Test("a clock put back does not scramble the recording")
    func clockBack() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        let start = rig.time
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 30)
        rig.advance(-1200)                                         // twenty minutes back
        Self.feed(r, rig, from: 30, count: 30)
        r.drain()
        let got = Self.walk(r, "cam", from: start)
        #expect(got.count == 60)
        #expect(got.allSatisfy { $0.1 != nil })
        #expect(zip(got, got.dropFirst()).allSatisfy { $0.0.0.t <= $0.1.0.t })
    }

    @Test("video older than the days asked for is cleared out, the newest piece never")
    func retention() {
        let rig = Rig(); defer { rig.clean() }
        rig.days = 1
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        var last = 0.0
        for _ in 0..<5 { Self.feed(r, rig, count: 20); last = rig.time; rig.advance(86_400 / 2) }     // five pieces, half a day apart
        rig.advance(-86_400 / 2)
        r.drain()
        #expect(rig.files("cam").filter { $0.hasSuffix(".bin") }.count == 5)
        let before = r.bytesOnDisk
        r.housekeepNow()
        let left = rig.files("cam").filter { $0.hasSuffix(".bin") }
        #expect(left.count == 3)                                   // the one being written, and those from half a day and a day ago
        #expect(rig.files("cam").filter { $0.hasSuffix(".idx") }.count == 3)
        #expect(r.bytesOnDisk < before && r.bytesOnDisk > 0)
        #expect(r.keyframe("cam", atOrBefore: last) != nil)
    }

    @Test("the video of a camera that was removed ages out too, and its empty folder goes")
    func removedCamera() {
        let rig = Rig(); defer { rig.clean() }
        rig.days = 1
        do {
            let r = rig.recorder()
            r.params("old", .h264, Self.sets)
            Self.feed(r, rig, "old", count: 20)
            r.drain()
        }
        rig.advance(3 * 86_400)
        let r = rig.recorder(usedBefore: true)                     // "old" is never mentioned again
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        r.housekeepNow(); r.drain()
        #expect(!FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("old").path))
        #expect(rig.files("cam").contains { $0.hasSuffix(".bin") })
    }

    @Test("old video that will not delete is reported, and does not make the clearing-out spin")
    func stuckDelete() {
        let rig = Rig(); defer { rig.clean() }
        rig.days = 1
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        rig.advance(3 * 86_400)
        Self.feed(r, rig, from: 20, count: 20)
        r.drain()
        rig.fail("delete")
        r.housekeepNow()
        #expect(r.notice.contains("could not clear out old video"))
        #expect(rig.files("cam").filter { $0.hasSuffix(".bin") }.count == 2)
        rig.fail()
        r.housekeepNow()
        #expect(r.notice == "")
        #expect(rig.files("cam").filter { $0.hasSuffix(".bin") }.count == 1)
    }

    @Test("deleting the recording deletes all of it, and recording carries on")
    func wipe() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 30)
        r.appendAudio("cam", AudioFormat(kind: .pcmu, rate: 8000, channels: 1), Data(count: 160))
        r.drain()
        r.wipe()
        #expect(rig.files("cam").allSatisfy { !$0.hasSuffix(".bin") && !$0.hasSuffix(".idx") && !$0.hasSuffix(".aud") })
        #expect(r.bytesOnDisk == 0)
        #expect(r.keyframe("cam", atOrBefore: rig.time) == nil)
        let again = rig.time
        Self.feed(r, rig, from: 30, count: 20)
        r.drain()
        let got = Self.walk(r, "cam", from: again)
        #expect(got.count == 20 && got.allSatisfy { $0.1 != nil })
    }

    @Test("sound is kept beside the picture and read back in order")
    func sound() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        let start = rig.time
        let f = AudioFormat(kind: .pcmu, rate: 8000, channels: 1)
        r.params("cam", .h264, Self.sets)
        for n in 0..<50 {
            r.append("cam", Self.frame(n), key: n % 10 == 0)
            r.appendAudio("cam", f, Data(repeating: UInt8(n), count: 160))
            rig.advance(0.1)
        }
        r.drain()
        let s = r.soundReader("cam", from: start).next(until: rig.time + 1)
        #expect(s.count == 50)
        #expect(s.enumerated().allSatisfy { $0.element.data == Data(repeating: UInt8($0.offset), count: 160) && $0.element.format == f })
    }

    @Test("a camera removed while the program runs has its files closed, its video aged out and its folder taken away")
    func removedWhileRunning() {
        let rig = Rig(); defer { rig.clean() }
        rig.days = 1
        let r = rig.recorder()
        r.params("gone", .h264, Self.sets)
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, "gone", count: 20)
        r.drain()
        // "gone" is never heard from again; "cam" keeps recording for three days
        for _ in 0..<6 { rig.advance(86_400 / 2); Self.feed(r, rig, count: 20); r.drain(); r.housekeepNow(); r.drain() }
        r.housekeepNow(); r.drain()
        #expect(!FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("gone").path))
        #expect(rig.files("cam").contains { $0.hasSuffix(".bin") })
        #expect(r.keyframe("cam", atOrBefore: rig.time) != nil)
        // and should it come back after all, it is recorded again
        r.params("gone", .h264, Self.sets)
        let back = rig.time
        Self.feed(r, rig, "gone", count: 20)
        r.drain()
        let got = Self.walk(r, "gone", from: back)
        #expect(got.count == 20 && got.allSatisfy { $0.1 != nil })
        #expect(r.paramSet("gone", got[0].0.pv)?.1 == Self.sets)
    }

    @Test("a camera that goes quiet and comes back within the days kept plays on both sides of the gap")
    func quietThenBack() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        let start = rig.time
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        rig.advance(3600); r.housekeepNow(); r.drain()             // its files are closed meanwhile
        let back = rig.time
        Self.feed(r, rig, from: 20, count: 20)
        r.drain()
        #expect(Self.walk(r, "cam", from: start).prefix(20).allSatisfy { $0.1 != nil })
        #expect(Self.walk(r, "cam", from: start).count == 40)
        #expect(Self.walk(r, "cam", from: back).count == 20)
    }

    @Test("when a camera's new settings cannot be saved, nothing is filed under the old ones")
    func settingsFail() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        let start = rig.time
        let newer = [Data([0x67, 9, 9, 9]), Data([0x68, 8])]
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        rig.fail("settings")
        r.params("cam", .h264, newer)                              // the camera changed its picture size
        Self.feed(r, rig, from: 20, count: 20)
        r.drain()
        #expect(Self.walk(r, "cam", from: start).count == 20)      // nothing new was kept
        #expect((r.health().first?.errors ?? 0) >= 1)
        rig.fail()
        Self.feed(r, rig, from: 40, count: 20)
        r.drain()
        let got = Self.walk(r, "cam", from: start)
        #expect(got.count == 40)
        #expect(got.prefix(20).allSatisfy { r.paramSet("cam", $0.0.pv)?.1 == Self.sets })
        #expect(got.suffix(20).allSatisfy { r.paramSet("cam", $0.0.pv)?.1 == newer })
        // and the list on disk is whole: a second start reads both
        let again = rig.recorder(usedBefore: true)
        #expect(Self.walk(again, "cam", from: start).allSatisfy { again.paramSet("cam", $0.0.pv) != nil })
    }

    @Test("sound cut off mid-packet by a crash does not garble the sound recorded after it")
    func tornSound() throws {
        let rig = Rig(); defer { rig.clean() }
        let start = rig.time
        let f = AudioFormat(kind: .pcmu, rate: 8000, channels: 1)
        func feed(_ r: Recording, _ from: Int) {
            for n in from..<(from + 20) {
                r.append("cam", Self.frame(n), key: n % 10 == 0)
                r.appendAudio("cam", f, Data(repeating: UInt8(n), count: 160))
                rig.advance(0.1)
            }
            r.drain()
        }
        do { let r = rig.recorder(); r.params("cam", .h264, Self.sets); feed(r, 0) }
        let aud = rig.dir.appendingPathComponent("cam/\(Int32(start / 600)).aud")
        let h = try FileHandle(forWritingTo: aud)
        try h.truncate(atOffset: try h.seekToEnd() - 60); try h.close()
        let r = rig.recorder(usedBefore: true)
        r.params("cam", .h264, Self.sets)
        feed(r, 20)
        let s = r.soundReader("cam", from: start).next(until: rig.time + 1)
        #expect(s.count == 39)                                     // the torn one is gone, everything else is whole
        #expect(s.allSatisfy { $0.data.count == 160 && Set($0.data).count == 1 && $0.format == f })
        #expect(s.last?.data == Data(repeating: 39, count: 160))
    }

    @Test("moments that are not real times are answered with nothing, at once")
    func nonsenseTimes() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.appendAudio("cam", AudioFormat(kind: .pcmu, rate: 8000, channels: 1), Data(count: 160))
        r.drain()
        let began = Date()
        for t in [Double.nan, .infinity, -.infinity, -5, 1e13, 1e300, Double(Int32.max) * 600 + 1] {
            #expect(r.keyframe("cam", atOrBefore: t) == nil || t.isFinite)
            _ = r.soundReader("cam", from: t).next(until: t)
            _ = r.soundReader("cam", from: rig.time - 1).next(until: t)
            _ = r.soundReader("nobody", from: t).next(until: 1e18)
            #expect(r.soundReader("cam", from: 5).next(until: rig.time + 5).count == 1)      // from 1970: straight to what there is
        }
        #expect(Date().timeIntervalSince(began) < 3)
        #expect(!FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("nobody").path))
        #expect(r.health().map { $0.camera } == ["cam"])           // asking about a camera does not make one
    }

    @Test("a hung disk cannot hold up whoever is told about it, and the warning stays for as long as frames are being let go")
    func hungDiskNotice() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.buffer = 50_000
        let told = Counter()
        let stuck = DispatchSemaphore(value: 0)
        let armed = Counter()
        r.onState = { _, _ in told.add(); if armed.value > 0 { stuck.wait() } }      // a listener that, once the disk hangs, does not come back
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        armed.add()
        rig.hold()
        // getting to the end of this at all shows the listener's slowness is not the camera's
        for n in 20..<400 { r.append("cam", Self.frame(n, size: 400), key: n % 10 == 0); rig.advance(0.1) }
        #expect(r.notice.contains("too slow or not answering"))
        rig.advance(600)
        // housekeeping itself is not stuck behind the camera's writing queue, and the warning is still there
        r.housekeepNow()
        #expect(r.notice.contains("too slow or not answering"))
        for _ in 0..<1000 { stuck.signal() }
        rig.release()
        r.drain()
        Self.feed(r, rig, from: 400, count: 20)
        r.drain()
        rig.advance(120)
        r.housekeepNow()
        r.drain()                                                  // the listener has been told by now
        #expect(r.notice == "")
        #expect(told.value >= 2)
    }

    @Test("a folder whose disk is not there is not quietly made on this machine's own disk")
    func diskAway() throws {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        let aside = rig.dir.deletingLastPathComponent().appendingPathComponent(rig.dir.lastPathComponent + "-away")
        defer { try? FileManager.default.removeItem(at: aside) }
        // the folder is there but empty, as a mount point is when its disk is not: the marker file is what is missed
        let again = Recording(folder: aside, usedBefore: true, days: { 3 }, clock: { rig.time }, housekeeping: false)
        #expect(!again.available)
        #expect(again.notice.contains("not connected"))
        again.params("cam", .h264, Self.sets)
        again.append("cam", Self.frame(0), key: true)
        again.drain()
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: aside.path)) ?? []).isEmpty)      // nothing was quietly made there
    }

    @Test("many cameras, readers, a clear-out and a delete all at once: no crash, no torn frame")
    func allAtOnce() {
        let rig = Rig(); defer { rig.clean() }
        rig.days = 0.05
        let r = rig.recorder()
        let ids = (0..<6).map { "cam\($0)" }
        for id in ids { r.params(id, .h265, Self.sets) }
        let bad = Counter()
        DispatchQueue.concurrentPerform(iterations: ids.count + 4) { k in
            if k < ids.count {
                for n in 0..<1500 {
                    r.append(ids[k], Self.frame(n, size: 300), key: n % 10 == 0)
                    if n % 5 == 0 { r.appendAudio(ids[k], AudioFormat(kind: .aac, rate: 16000, channels: 1), Data(count: 90)) }
                    if n % 50 == 0 { rig.advance(30) }
                    if n == 700 { r.params(ids[k], .h265, Self.sets + [Data([9])]) }
                }
            } else if k == ids.count {
                for _ in 0..<40 { r.housekeepNow(); _ = r.health(); _ = r.bytesPerDay(); _ = r.start() }
            } else if k == ids.count + 1 {
                for _ in 0..<3 { usleep(20_000); r.wipe() }
            } else {
                for _ in 0..<300 {
                    let id = ids[Int.random(in: 0..<ids.count)]
                    var f = r.keyframe(id, atOrBefore: rig.time)
                    var steps = 0
                    while let g = f, steps < 40 {
                        // a piece may be cleared out under a reader (nil), but what is read must be a whole frame
                        if let d = r.read(id, g), d.first?.count != 300 { bad.add() }
                        _ = r.paramSet(id, g.pv)
                        f = r.next(id, after: g); steps += 1
                    }
                }
            }
        }
        r.drain()
        #expect(bad.value == 0)
        #expect(r.health().allSatisfy { $0.errors == 0 })
        for id in ids { #expect(Self.walk(r, id, from: rig.time).allSatisfy { $0.1 != nil }) }
    }

    @Test("a folder chosen while running is protected too: when its disk goes, nothing is made in its place")
    func unpluggedAfterChoosing() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()                                     // never used before: the folder is made, and marked
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        try? FileManager.default.removeItem(at: rig.dir)           // the disk is pulled out: its path is simply not there
        r.housekeepNow()
        Self.feed(r, rig, from: 20, count: 20)
        r.drain()
        #expect(!r.available)
        #expect(r.notice.contains("not connected"))
        #expect(!FileManager.default.fileExists(atPath: rig.dir.path))
    }

    @Test("nothing a camera says about its sound can stop the program")
    func absurdSound() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 10)
        for (rate, ch) in [(-1, 1), (Int.max, 1), (8000, -3), (8000, 100_000), (Int.min, Int.min)] {
            r.appendAudio("cam", AudioFormat(kind: .pcmu, rate: rate, channels: ch), Data(count: 160))
        }
        r.appendAudio("cam", AudioFormat(kind: .pcmu, rate: 8000, channels: 1), Data(count: 160))
        r.drain()
        #expect(r.soundReader("cam", from: rig.time - 5).next(until: rig.time + 1).count == 6)
    }

    @Test("a camera that keeps flipping between two settings has two noted, however often it flips")
    func flipping() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        let start = rig.time
        let other = [Data([0x67, 9, 9, 9]), Data([0x68, 8])]
        for round in 0..<200 {
            r.params("cam", .h264, round % 2 == 0 ? Self.sets : other)
            Self.feed(r, rig, from: round * 10, count: 10)
        }
        r.drain()
        let got = Self.walk(r, "cam", from: start)
        #expect(got.count == 2000)
        #expect(Set(got.map { $0.0.pv }) == [0, 1])
        #expect(got.enumerated().allSatisfy { r.paramSet("cam", $0.element.0.pv)?.1 == (($0.offset / 10) % 2 == 0 ? Self.sets : other) })
        // and after a restart the same two are still the only ones
        let again = rig.recorder(usedBefore: true)
        _ = again
        #expect(r.paramSet("cam", 2) == nil)
    }

    @Test("deleting everything: what the disk will not let go of is still known, and a delete that timed out does not happen later")
    func wipeOnABadDisk() {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.wipeWait = 0.3
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        rig.fail("delete")
        r.wipe(); r.drain()
        #expect(rig.files("cam").contains { $0.hasSuffix(".bin") })
        #expect(r.start() < rig.time - 1)                          // the piece is still on the books, so it will age out
        rig.fail()
        // now the disk hangs with a frame on its way: the delete waits behind it, gives up, and must not run afterwards
        rig.hold()
        r.append("cam", Self.frame(20), key: true); rig.advance(0.1)
        r.wipe()
        rig.release()
        Self.feed(r, rig, from: 21, count: 9)
        r.drain()
        #expect(rig.files("cam").contains { $0.hasSuffix(".bin") })
        #expect(r.latestKeyframe("cam") != nil)
    }

    @Test("a camera that goes quiet until it is forgotten, then sends again without saying its settings afresh, is recorded again")
    func forgottenThenBack() {
        let rig = Rig(); defer { rig.clean() }
        rig.days = 1
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        Self.feed(r, rig, count: 20)
        r.drain()
        rig.advance(3 * 86_400)
        r.housekeepNow(); r.drain()                                // its video has aged out
        r.housekeepNow(); r.drain()                                // and now nothing is left of it: it is forgotten
        #expect(r.health().isEmpty)
        let back = rig.time
        Self.feed(r, rig, from: 100, count: 20)                    // the same connection comes back to life
        r.drain()
        let got = Self.walk(r, "cam", from: back)
        #expect(got.count == 20)
        #expect(r.paramSet("cam", got.first?.0.pv ?? -1)?.1 == Self.sets)
    }

    @Test("free space is measured afresh every time, through the same folder URL the recorder keeps for its whole life")
    func freeSpaceIsFresh() throws {
        let rig = Rig(); defer { rig.clean() }
        try FileManager.default.createDirectory(at: rig.dir, withIntermediateDirectories: true)
        let kept = rig.dir                                                  // asked again and again, as the recorder does
        let before = Recording.space(kept).free
        let big = rig.dir.appendingPathComponent("filler")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let h = try FileHandle(forWritingTo: big)
        let chunk = Data(count: 32 << 20)
        for _ in 0..<12 { try h.write(contentsOf: chunk) }                  // 384 MB
        try h.synchronize(); try h.close()
        let after = Recording.space(kept).free
        #expect(before - after > 250_000_000, "free space went from \(before) to \(after) after writing 384 MB")
    }

    @Test("movement and a detection from outside working on one event do not undo each other")
    func eventsMerge() {
        let rig = Rig(); defer { rig.clean() }
        let log = EventLog(folder: rig.dir.appendingPathComponent("events"))
        // the movement detector's copy, made when the event began
        var moving = CamEvent(id: "aaaaaaaaaaaaaaaa", camera: "cam", start: 100, end: 100, peak: 0.1)
        log.merge(moving)
        // a detection from outside adds its label and keeps the event going, then a picture is made
        log.update(moving.id) { $0.labels["person"] = 1; $0.end = 130 }
        log.update(moving.id) { $0.hasPicture = true }
        // the movement detector saves its own, older copy as the movement grows
        moving.end = 120; moving.peak = 0.3
        log.merge(moving)
        let e = log.list(from: 0, to: 1000).first
        #expect(e?.end == 130 && e?.peak == 0.3 && e?.labels["person"] == 1 && e?.hasPicture == true)
        #expect(log.update("nobody") { $0.end = 1 } == nil)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }
}

extension RecordingTests {
    @Test("Buffered standard video and audio keep their timing across wrap and a ten-minute boundary")
    func bufferedStandard() throws {
        let rig = Rig(start: 1_800_000_590); defer { rig.clean() }
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        let begin = rig.time, fmt = AudioFormat(kind: .pcma, rate: 8000, channels: 1)
        // Three delivery stalls measured on the relay, then a longer synthetic one.
        let stalls = [(200, 3.069), (420, 1.47), (485, 3.061), (710, 6.2)]
        for i in 0..<1000 {
            let sent = Double(i) / 25
            let arrival = stalls.reduce(sent) { time, stall in
                i >= stall.0 ? max(time, Double(stall.0) / 25 + stall.1) : time
            }
            let v = (UInt32.max - 800_000) &+ UInt32(i * 3600)
            let a = (UInt32.max - 70_000) &+ UInt32(i * 320)
            r.append("cam", Self.frame(i), key: i % 25 == 0, rtp: v, at: begin + arrival)
            r.appendAudio("cam", fmt, Data(repeating: UInt8(truncatingIfNeeded: i), count: 320), rtp: a, at: begin + arrival)
        }
        rig.advance(40); r.drain()
        let frames = Self.walk(r, "cam", from: begin)
        let sound = r.soundReader("cam", from: begin).next(until: begin + 41)
        try #require(frames.count == 1000 && sound.count == 1000)
        #expect(Set(frames.map { $0.0.chunk }).count == 2)
        #expect(frames.enumerated().allSatisfy { $0.element.1 == Self.frame($0.offset) })
        let v = frames.enumerated().map { abs($0.element.0.t - begin - Double($0.offset) / 25) }.max()!
        let a = sound.enumerated().map { abs($0.element.t - begin - Double($0.offset) / 25) }.max()!
        #expect(v < 0.01)
        #expect(a < 0.01)
        #expect(r.health().first?.pauses == 4)
    }

    @Test("All that an event-only camera holds back reaches the disk when the event begins")
    func heldBackFits() throws {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        var p = RecordingPlan(); p.before = 5; p.after = 5; p.week = String(repeating: "e", count: 336)
        let signals = RecordingSignals(["cam": p]), gate = RecordingGate("cam", signals), t = rig.time
        let size = 1_000_000                          // 30 MB in the half minute since the last complete picture
        for i in 0...30 {
            if i == 30 { signals.trigger("cam", t + 30) }
            gate.push(key: i == 0, bytes: size, at: t + Double(i), finish: {}) { at in
                r.append("cam", [Data([i == 0 ? 0x65 : 0x41]) + Data(repeating: UInt8(i + 1), count: size - 1)], key: i == 0, rtp: UInt32(i * 90000), at: at)
            }
        }
        rig.advance(31); r.drain()
        #expect(Self.walk(r, "cam", from: t).count == 31)
    }

    @Test("A camera whose own clock runs at the wrong speed is recorded by the time its pictures arrive", arguments: [3, 12])
    func falseClock(rate: Int) throws {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        let t = rig.time, count = rate * 180
        var at = [Double]()
        for i in 0..<count {
            var s = Double(i) / Double(rate)
            let into = s.truncatingRemainder(dividingBy: 60)
            if s > 59, into < 0.4 { s += 0.4 - into }          // a short stall each minute
            at.append(s)
            r.append("cam", Self.frame(i), key: i % rate == 0, rtp: UInt32(i * 3600), at: t + s)     // numbered as 25 a second
        }
        rig.advance(181); r.drain()
        let kept = Self.walk(r, "cam", from: t)
        try #require(kept.count == count)
        let wrong = kept.enumerated().map { abs($0.element.0.t - t - at[$0.offset]) }.max()!
        #expect(wrong < 2, "\(wrong) s out")
    }

    @Test("Source loss and reconnects remain visible in the standard recording")
    func standardSourceLoss() throws {
        let rig = Rig(); defer { rig.clean() }
        let r = rig.recorder()
        r.params("cam", .h264, Self.sets)
        let t = rig.time
        for i in [0,1,2,78,79,80,160,161] {
            if i == 160 { r.endSegment("cam") }
            r.append("cam", Self.frame(i), key: true, rtp: UInt32((i % 160) * 3600), at: t + Double(i)/25)
        }
        rig.advance(7); r.drain()
        let pictures = Self.walk(r, "cam", from: t)
        try #require(pictures.count == 8)
        #expect(pictures[3].0.t - pictures[2].0.t > 3)
        #expect(pictures[6].0.t - pictures[5].0.t > 3)
        #expect(r.health().first?.pauses == 1)
    }
}
