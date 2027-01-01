import Foundation
import Testing
@testable import CamKit

/// The full-quality recording: real pictures go in as a camera would send them, and what is on disk afterwards is
/// looked at as files (names, sizes, what an ordinary tool reads from them). The disk is made to fill, hang and
/// vanish, and the clock is the test's own.
@Suite("The full-quality recording")
struct VaultTests {
    final class Rig: @unchecked Sendable {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("camdwell-vaulttest-\(UUID().uuidString)", isDirectory: true)
        private let lock = NSLock()
        private var now: Double
        private var failing = Set<String>()
        private var held = false
        private let gate = NSCondition()
        var rtp: UInt32 = 4_000_000_000                // close to wrapping round, as a camera's clock may be
        private var next = 0

        init(start: Double = 1_796_145_000) { now = start }
        var time: Double { lock.lock(); defer { lock.unlock() }; return now }
        func advance(_ s: Double) { lock.lock(); now += s; lock.unlock() }
        func fail(_ ops: String...) { lock.lock(); failing = Set(ops); lock.unlock() }
        func hold() { gate.lock(); held = true; gate.unlock() }
        func release() { gate.lock(); held = false; gate.broadcast(); gate.unlock() }
        func clean() { release(); try? FileManager.default.removeItem(at: dir) }

        func vault(usedBefore: Bool = false) -> Vault {
            let v = Vault(folder: dir, usedBefore: usedBefore, clock: { [self] in time }, housekeeping: false, wait: true)
            v.fault = { [self] _, op in
                gate.lock(); while held { gate.wait() }; gate.unlock()
                lock.lock(); let bad = failing.contains(op); lock.unlock()
                if bad { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) }
            }
            return v
        }

        static let clip = FakeClip.load(.h265, .main)
        static func isKey(_ au: [Data]) -> Bool { au.contains { (16...23).contains(($0[$0.startIndex] >> 1) & 0x3f) } }

        /// Sends `count` pictures of the clip, 25 a second, starting on a complete one. Returns how many were complete ones.
        @discardableResult
        func feed(_ v: Vault, _ id: String = "cam", count: Int, sound: Bool = false) -> Int {
            var keys = 0
            while !Rig.isKey(Rig.clip.frames[next % Rig.clip.frames.count]) { next += 1 }
            for _ in 0..<count {
                let au = Rig.clip.frames[next % Rig.clip.frames.count]; next += 1
                let key = Rig.isKey(au)
                if key { keys += 1 }
                v.append(id, au, key: key, rtp: rtp)
                if sound { v.appendAudio(id, Data(repeating: 0xd5, count: 320)) }
                rtp &+= 3600
                advance(0.04)
            }
            return keys
        }

        func files(_ folder: String) -> [String] {
            let base = dir.appendingPathComponent(folder)
            var out = [String]()
            for day in ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []).sorted() {
                for f in ((try? FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent(day).path)) ?? []).sorted() { out.append(day + "/" + f) }
            }
            return out
        }
    }

    static func start(_ v: Vault, _ id: String = "cam", name: String = "Garden", keep: Vault.Keep? = nil, sound: AudioFormat? = nil) {
        v.cameras([(id: id, name: name, keep: keep)])
        v.params(id, .h265, Rig.clip.sets)
        v.sound(id, sound)
    }

    @Test("files still change every ten minutes when complete pictures never fall on the minute", arguments: [3, 7])
    func lateCompletePictures(position: Int) throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        let began = rig.time
        let key = try #require(Rig.clip.frames.first(where: Rig.isKey)), other = try #require(Rig.clip.frames.first { !Rig.isKey($0) })
        // ten pictures in a burst each second, the complete one always somewhere in the middle
        for second in 0..<2400 {
            for i in 0..<10 {
                v.append("cam", i == position ? key : other, key: i == position, rtp: rig.rtp)
                rig.rtp &+= 9000; rig.advance(i == 9 ? 0.955 : 0.005)
            }
            if second % 600 == 0 { usleep(10_000) }
        }
        v.close()
        #expect((4...6).contains(v.files("cam").count), "\(v.files("cam").count) files in forty minutes")
        #expect(!v.pieces("cam", from: began + 1900, to: began + 2300).isEmpty)
    }

    /// A weak link holds pictures back and then delivers them all at once. Nothing is missing, so the recording may
    /// show no hole, and its clock must still be right afterwards.
    @Test("a link that stalls again and again leaves no false hole and no false time",
          arguments: [[20.0, 35, 50, 65], [20, 24, 28, 32, 36, 40, 44], [20, 90, 160], [20, 28.5]])
    func repeatedStalls(stalls: [Double]) throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        let began = rig.time
        let key = try #require(Rig.clip.frames.first(where: Rig.isKey)), other = try #require(Rig.clip.frames.first { !Rig.isKey($0) })
        let length = 3.0, total = 240
        for i in 0..<(total * 25) {
            let taken = Double(i) * 0.04
            let arrives = stalls.first { taken >= $0 && taken < $0 + length }.map { $0 + length } ?? taken
            let wait = began + arrives - rig.time
            if wait > 0 { rig.advance(wait) }
            v.append("cam", i % 25 == 0 ? key : other, key: i % 25 == 0, rtp: rig.rtp)
            rig.rtp &+= 3600
            if i % 500 == 0 { usleep(5_000) }
        }
        v.close()
        let times = VaultReaderTests.all(try #require(v.cursor("cam", at: began))).map(\.t)
        #expect(times.count == total * 25)
        let widest = zip(times, times.dropFirst()).map { $1 - $0 }.max() ?? 0
        #expect(widest < 0.2, "a hole of \(widest) s where nothing was missing")
        #expect(abs((times.last ?? 0) - began - Double(total)) < 0.5, "the clock ended \((times.last ?? 0) - began - Double(total)) s out")
    }

    /// The same burst after a hole that is real: a clock put too far ahead comes back by itself.
    @Test("a recording clock that has got ahead is brought back")
    func clockAhead() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        let began = rig.time
        let key = try #require(Rig.clip.frames.first(where: Rig.isKey)), other = try #require(Rig.clip.frames.first { !Rig.isKey($0) })
        // too long a silence to be taken for a stall, and then everything after all
        for i in 0..<(300 * 25) {
            let taken = Double(i) * 0.04
            let wait = began + (taken >= 20 && taken < 32 ? 32 : taken) - rig.time
            if wait > 0 { rig.advance(wait) }
            v.append("cam", i % 25 == 0 ? key : other, key: i % 25 == 0, rtp: rig.rtp)
            rig.rtp &+= 3600
            if i % 500 == 0 { usleep(5_000) }
        }
        v.close()
        let times = VaultReaderTests.all(try #require(v.cursor("cam", at: began))).map(\.t)
        #expect(times.count == 300 * 25)
        #expect(abs((times.last ?? 0) - began - 300) < 0.5, "the clock ended \((times.last ?? 0) - began - 300) s out")
        #expect(zip(times, times.dropFirst()).allSatisfy { $1 > $0 })
    }

    @Test("what a camera sends becomes a file any player reads: every picture, and the sound beside it")
    func plays() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v, sound: AudioFormat(kind: .pcma, rate: 8000, channels: 1))
        let began = rig.time
        rig.feed(v, count: 500, sound: true)
        v.close()
        let names = rig.files("Garden")
        #expect(names.count == 1)
        let (day, time) = Vault.stamp(began)
        #expect(names.first == "\(day)/Garden-\(time).mp4")
        #expect(Vault.start(ofFileNamed: "Garden-\(time).mp4") == began.rounded(.down))
        let f = try #require(v.files("cam").first)
        #expect(f.bytes == Int64((try FileManager.default.attributesOfItem(atPath: f.url.path)[.size] as? NSNumber)?.intValue ?? -1))
        #expect(v.health().first?.errors == 0 && v.notice == "")
        guard let p = MP4WriterTests.probe(f.url) else { return }
        #expect(p.errors == "", "ffprobe complained: \(p.errors)")
        #expect(p.streams == ["video,hevc,640,360", "audio,pcm_alaw,8000,1"])
        #expect(p.packets.first == 500)
        #expect(abs(p.seconds - 20) < 0.3)
    }

    @Test("names and times: a file's name gives back the moment it starts, for any date")
    func stamps() {
        for t in [0.0, 951_782_400, 1_709_164_799, 1_709_164_800, 1_796_145_000, 4_102_444_799, 1_796_145_000.9] {
            let (day, time) = Vault.stamp(t)
            #expect(Vault.start(ofFileNamed: "X-\(time).mp4") == t.rounded(.down), "\(t) -> \(time)")
            #expect(day.count == 10 && time.count == 16)
        }
        #expect(Vault.stamp(951_782_400).time == "20000229T000000Z")
        #expect(Vault.stamp(1_796_145_000).day == "2026-12-01")
        for bad in ["", "Garden.mp4", "Garden-20261301T000000Z.mp4", "Garden-2026120XT000000Z.mp4", "._Garden-20261201T000000Z.mp4x", "Garden-20261201T000000Z.txt"] {
            #expect(Vault.start(ofFileNamed: bad) == nil, "\(bad)")
        }
        #expect(Vault.safe("Front/Door: 1") == "Front-Door- 1")
        #expect(Vault.safe("...") == "camera" && Vault.safe("  ") == "camera")
        #expect(Vault.safe(".hidden") == "hidden")
    }

    @Test("a camera that alters its settings every few seconds stays in one file, and each complete picture carries the settings it goes with")
    func alteredSets() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        var other = Rig.clip.sets
        other[2][other[2].endIndex - 1] ^= 0x10                    // the last set (the picture settings), one bit different
        rig.feed(v, count: 100)
        v.params("cam", .h265, other); rig.feed(v, count: 100)
        v.params("cam", .h265, Rig.clip.sets); rig.feed(v, count: 100)
        v.params("cam", .h265, other); rig.feed(v, count: 100)
        // and once between complete pictures: the picture the sets first go with carries them
        v.params("cam", .h265, Rig.clip.sets)
        let between = try #require(Rig.clip.frames.first { !Rig.isKey($0) })
        v.append("cam", between, key: false, rtp: rig.rtp); rig.rtp &+= 3600; rig.advance(0.04)
        v.close()
        #expect(rig.files("Garden").count == 1, "\(rig.files("Garden"))")
        #expect(v.health().first?.errors == 0)
        // read back: every complete picture of the altered stretches begins with the altered sets, the others with none
        let c = try #require(VaultCursor(files: v.files("cam"), at: rig.time - 16.04 + 0.01))
        var kinds = [Int](), pictures = 0, last = [Data](), lastKey = true
        repeat {
            let nals = try #require(c.read()); pictures += 1
            last = nals; lastKey = c.key
            let lead = nals.prefix { (32...34).contains(($0[$0.startIndex] >> 1) & 0x3f) }
            // (the test clip sends its own sets with each complete picture as well: what the recorder adds comes first)
            if c.key { kinds.append(Array(lead.prefix(3)) == other ? (lead.count <= 6 ? 1 : 2) : (lead.count <= 3 ? 0 : 2)) }
        } while c.advance()
        #expect(pictures == 401)
        #expect(!lastKey && Array(last.prefix(3)) == Rig.clip.sets && last.count == between.count + 3)
        #expect(!kinds.contains(2), "a picture carried settings more than once")
        #expect(kinds.first == 0 && kinds.last == 1 && kinds.contains(1))
        var runs = [Int](); for k in kinds where runs.last != k { runs.append(k) }
        #expect(runs == [0, 1, 0, 1], "\(kinds)")
        // a second start in the altered stretch has what it needs at its first picture
        let mid = try #require(VaultCursor(files: v.files("cam"), at: rig.time - 2.04))
        let lead = Array(try #require(mid.read()).prefix(3))
        #expect(mid.key && lead == other)
        // a different picture altogether still begins a new file
        let w = rig.vault(); Self.start(w, "x", name: "Other")
        rig.feed(w, "x", count: 50)
        let h264 = FakeClip.load(.h264, .main)
        w.params("x", .h264, h264.sets)
        var n = 0; while !h264.frames[n].contains(where: { $0[$0.startIndex] & 0x1f == 5 }) { n += 1 }
        for i in 0..<30 { let au = h264.frames[(n + i) % h264.frames.count]; w.append("x", au, key: au.contains { $0[$0.startIndex] & 0x1f == 5 }, rtp: rig.rtp); rig.rtp &+= 3600; rig.advance(1.5) }
        w.close()
        #expect(rig.files("Other").count == 2, "\(rig.files("Other"))")
        guard let p = MP4WriterTests.probe(v.files("cam")[0].url) else { return }
        #expect(p.errors == "", "ffprobe complained: \(p.errors)")
        #expect(p.packets.first == 401)
    }

    @Test("a new file starts every ten minutes, on a complete picture")
    func rollover() {
        let rig = Rig(start: 1_796_145_000 - 8); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        for _ in 0..<4 { rig.feed(v, count: 250); rig.advance(290) }      // ten seconds of video every five minutes
        v.close()
        let names = rig.files("Garden")
        #expect(names.count == 2, "\(names)")
        let starts = v.files("cam").map { $0.start }
        #expect(starts.count == 2 && starts[1] - starts[0] >= 600)
    }

    @Test("a folder that was used before and is not there now is not made again: nothing is recorded, and it says so")
    func shareMissing() {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault(usedBefore: true)
        Self.start(v)
        rig.feed(v, count: 100)
        v.close()
        #expect(!v.available && v.notice.contains("not connected"))
        #expect(!FileManager.default.fileExists(atPath: rig.dir.path))
    }

    @Test("a share that goes away while recording: nothing is written in its place, and recording takes up again when it is back")
    func shareGoesAndReturns() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        rig.feed(v, count: 100); v.drain()
        let aside = rig.dir.deletingLastPathComponent().appendingPathComponent("aside-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: rig.dir, to: aside)           // the share is unmounted
        try FileManager.default.createDirectory(at: rig.dir, withIntermediateDirectories: true)     // its empty mount point stays behind
        rig.feed(v, count: 100); v.drain()
        v.housekeepNow()
        #expect(!v.available && v.notice.contains("not connected"))
        rig.feed(v, count: 100); v.drain()
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: rig.dir.path)) ?? ["?"]).isEmpty)
        try FileManager.default.removeItem(at: rig.dir)
        try FileManager.default.moveItem(at: aside, to: rig.dir)           // and is mounted again
        v.housekeepNow()
        #expect(v.available && v.notice == "")
        rig.feed(v, count: 100)                                            // the camera never left, and does not say its settings again
        v.close()
        #expect(rig.files("Garden").count == 2)
    }

    @Test("a full disk is counted and said; the next complete picture after it starts a new file")
    func diskFull() {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        rig.feed(v, count: 100); v.drain()
        rig.fail("write")
        rig.feed(v, count: 100); v.drain()
        #expect((v.health().first?.errors ?? 0) >= 1)
        #expect(v.health().first?.lastError == "the disk is full")
        #expect(v.notice.contains("the disk is full"))
        #expect(rig.files("Garden").count == 1)                          // no trail of empty files while the disk is full
        rig.fail()
        rig.advance(12)
        rig.feed(v, count: 100)
        v.close()
        #expect(rig.files("Garden").count == 2)
    }

    @Test("a disk that hangs costs pictures, never the camera: sending returns at once and the loss is counted")
    func hungDisk() {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        v.buffer = 400_000
        Self.start(v)
        rig.feed(v, count: 60); v.drain()
        rig.hold()
        let began = Date()
        rig.feed(v, count: 3000)
        #expect(Date().timeIntervalSince(began) < 5)
        #expect((v.health().first?.dropped ?? 0) > 100)
        #expect(v.notice.contains("too slow or not answering"))
        rig.release()
        v.drain()
        rig.feed(v, count: 200)
        v.close()
        #expect((v.files("cam").last?.bytes ?? 0) > 1000)
    }

    @Test("a camera that sends a picture a second keeps its true pace in the file")
    func slowCamera() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        var n = 0
        while !Rig.isKey(Rig.clip.frames[n]) { n += 1 }
        for i in 0..<30 {
            let au = Rig.clip.frames[(n + i) % Rig.clip.frames.count]
            v.append("cam", au, key: Rig.isKey(au), rtp: rig.rtp)
            rig.rtp &+= 90_000; rig.advance(1)
        }
        v.close()
        let f = try #require(v.files("cam").first)
        guard let p = MP4WriterTests.probe(f.url) else { return }
        #expect(p.errors == "", "ffprobe complained: \(p.errors)")
        #expect(p.packets.first == 30)
        #expect(abs(p.seconds - 30) < 1.5)
    }

    @Test("the file being written is never cleared out, however long the disk has kept it waiting")
    func openFileStays() {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v, keep: Vault.Keep(days: 0, bytes: 1))
        rig.feed(v, count: 50); v.drain()
        #expect(rig.files("Garden").count == 1)
        rig.advance(2000)                                                  // nothing written for over half an hour
        v.housekeepNow(); v.drain()
        #expect(rig.files("Garden").count == 1)
    }

    @Test("a long camera name is shortened to a folder name with no space or dot at its end")
    func longNames() {
        let n = Vault.safe(String(repeating: "a", count: 39) + " " + String(repeating: "b", count: 60))
        #expect(n == String(repeating: "a", count: 39))
        #expect(Vault.safe(String(repeating: "a", count: 39) + "." + String(repeating: "b", count: 60)) == String(repeating: "a", count: 39))
    }

    @Test("each camera keeps what it was asked to: by days, by size; a camera that has gone is cleared out too")
    func retention() {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        v.cameras([(id: "a", name: "Garden", keep: Vault.Keep(days: 1)), (id: "b", name: "Pool", keep: Vault.Keep(days: 0, bytes: 1)), (id: "c", name: "Gate", keep: nil)])
        for id in ["a", "b", "c"] { v.params(id, .h265, Rig.clip.sets) }
        for _ in 0..<4 {                                                   // four files each, half a day apart
            for id in ["a", "b", "c"] { rig.feed(v, id, count: 50); rig.advance(-2) }
            v.close(); rig.advance(43_200)
        }
        #expect(rig.files("Garden").count == 4 && rig.files("Pool").count == 4 && rig.files("Gate").count == 4)
        v.cameras([(id: "a", name: "Garden", keep: Vault.Keep(days: 1)), (id: "b", name: "Pool", keep: Vault.Keep(days: 0, bytes: 1))])      // Gate is removed
        v.keepDefault = Vault.Keep(days: 0.75)
        v.housekeepNow(); v.drain()
        #expect(rig.files("Garden").count == 2)                            // those from the last day
        #expect(rig.files("Pool").count == 0)                              // over its size: all that is closed goes
        #expect(rig.files("Gate").count == 1)                              // the standard rule, for a camera no longer there
        rig.advance(86_400)
        v.housekeepNow(); v.drain()
        #expect(!FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("Gate").path))
    }

    @Test("a camera that sends a complete picture only rarely loses nothing: a long stretch is written in parts")
    func longStretch() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        let key = try #require(Rig.clip.frames.first { Rig.isKey($0) }), other = try #require(Rig.clip.frames.first { !Rig.isKey($0) })
        v.append("cam", key, key: true, rtp: 0)
        for n in 1...3200 { v.append("cam", other, key: false, rtp: UInt32(n) * 3600); rig.advance(0.04) }
        v.close()
        let f = try #require(v.files("cam").first)
        #expect(v.files("cam").count == 1)
        #expect(v.health().first?.dropped == 0 && v.health().first?.errors == 0)
        let pieces = MP4WriterTests.boxes(try Data(contentsOf: f.url)).filter { $0.0 == "moof" }.count
        #expect(pieces == 3)                                               // 1500, 1500 and the rest
        guard let p = MP4WriterTests.probe(f.url) else { return }
        #expect(p.packets.first == 3201)
    }

    @Test("the folder is looked at in the background: making the vault never waits on the disk")
    func opensInBackground() {
        let rig = Rig(); defer { rig.clean() }
        let v = Vault(folder: rig.dir, usedBefore: false, clock: { rig.time }, housekeeping: false)
        v.drain()                                                           // the look has had its turn
        #expect(v.available && v.notice == "")
        #expect(v.space.total > 0)
        let gone = Vault(folder: rig.dir.appendingPathComponent("not-mounted"), usedBefore: true, clock: { rig.time }, housekeeping: false)
        gone.drain()
        #expect(!gone.available && gone.notice.contains("not connected"))
    }

    @Test("a second start finds what is there, and carries on in new files")
    func restart() {
        let rig = Rig(); defer { rig.clean() }
        do { let v = rig.vault(); Self.start(v); rig.feed(v, count: 100); v.close() }
        rig.advance(30)
        let v = rig.vault(usedBefore: true)
        Self.start(v)
        #expect(v.files("cam").count == 1)
        rig.feed(v, count: 100)
        v.close()
        #expect(v.files("cam").count == 2 && rig.files("Garden").count == 2)
        #expect(v.bytesOnDisk > 10_000)
    }

    @Test("a camera that is renamed carries on under its new name; two of one name do not share a folder")
    func naming() {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        rig.feed(v, count: 60); v.close()
        Self.start(v, name: "Back Garden")
        rig.advance(5)
        rig.feed(v, count: 60); v.close()
        #expect(rig.files("Garden").count == 1 && rig.files("Back Garden").count == 1)
        v.cameras([(id: "one", name: "Twin", keep: nil), (id: "two", name: "Twin", keep: nil)])
        for id in ["one", "two"] { v.params(id, .h265, Rig.clip.sets); rig.feed(v, id, count: 60) }
        v.close()
        #expect(rig.files("Twin").count == 1 && rig.files("Twin (two)").count == 1)
        // a third of the same name, even one that sorts first, does not take a folder that is already someone's
        v.cameras([(id: "aaa", name: "Twin", keep: nil), (id: "one", name: "Twin", keep: nil), (id: "two", name: "Twin", keep: nil)])
        rig.advance(5)
        for id in ["aaa", "one", "two"] { v.params(id, .h265, Rig.clip.sets); rig.feed(v, id, count: 60) }
        v.close()
        #expect(rig.files("Twin").count == 2 && rig.files("Twin (two)").count == 2 && rig.files("Twin (aaa)").count == 1)
    }

    @Test("a camera that is removed or renamed keeps what it had in hand; after a stop nothing more is taken in")
    func inHandAndStop() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        Self.start(v)
        rig.feed(v, count: 100)
        v.cameras([])                                                       // removed, with pictures in hand
        v.drain()
        let f = try #require(((try? FileManager.default.contentsOfDirectory(at: rig.dir.appendingPathComponent("Garden"), includingPropertiesForKeys: nil)) ?? []).first)
        let file = try #require(((try? FileManager.default.contentsOfDirectory(at: f, includingPropertiesForKeys: nil)) ?? []).first)
        if let p = MP4WriterTests.probe(file) { #expect(p.packets.first == 100) }
        Self.start(v, name: "Pool")
        rig.advance(5)
        rig.feed(v, count: 100)
        v.stop()
        let before = rig.files("Pool")
        #expect(before.count == 1 && !v.available)
        rig.advance(5)
        rig.feed(v, count: 100); v.drain()
        #expect(rig.files("Pool") == before)
    }
}
