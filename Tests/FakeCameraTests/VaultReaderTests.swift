import Foundation
import Testing
@testable import CamKit

/// Reading the full-quality recording back: what went in comes out, picture for picture, from any moment, across
/// files, and a file that was cut short or is rubbish ends quietly.
@Suite("Looking back in the full-quality recording")
struct VaultReaderTests {
    typealias Rig = VaultTests.Rig

    /// Every picture from the cursor's place to the end.
    static func all(_ c: VaultCursor) -> [(t: Double, key: Bool, nals: [Data])] {
        var out = [(t: Double, key: Bool, nals: [Data])]()
        repeat { guard let n = c.read() else { break }; out.append((c.t, c.key, n)) } while c.advance()
        return out
    }

    @Test("what was recorded is read back exactly: every picture, in order, at its own time")
    func roundTrip() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v, sound: AudioFormat(kind: .pcma, rate: 8000, channels: 1))
        let began = rig.time
        var n = 0
        while !Rig.isKey(Rig.clip.frames[n]) { n += 1 }
        var sent = [[Data]]()
        for i in 0..<300 {
            let au = Rig.clip.frames[(n + i) % Rig.clip.frames.count]
            sent.append(au)
            v.append("cam", au, key: Rig.isKey(au), rtp: rig.rtp)
            v.appendAudio("cam", Data(repeating: 0xd5, count: 320))
            rig.rtp &+= 3600; rig.advance(0.04)
        }
        v.close()
        let c = try #require(v.cursor("cam", at: began))
        #expect(c.codec == .h265 && c.sets == Rig.clip.sets)
        let got = Self.all(c)
        #expect(got.count == 300)
        #expect(got.map { $0.nals } == sent)
        #expect(got.first?.key == true && abs((got.first?.t ?? 0) - began) < 0.01)
        #expect(abs((got.last?.t ?? 0) - (began + 299 * 0.04)) < 0.05)
        #expect(zip(got, got.dropFirst()).allSatisfy { $1.t > $0.t })
        #expect(zip(got, sent).allSatisfy { $0.key == Rig.isKey($1) })
    }

    @Test("a moment in the middle starts on the complete picture at or before it; a moment before anything gives nothing")
    func seeking() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        let began = rig.time
        rig.feed(v, count: 500)
        v.close()
        let whole = Self.all(try #require(v.cursor("cam", at: began)))
        let keys = whole.filter { $0.key }.map { $0.t }
        try #require(keys.count >= 3)
        let asked = keys[2] + 0.1
        let c = try #require(v.cursor("cam", at: asked))
        #expect(c.key && abs(c.t - keys[2]) < 0.001)
        #expect(Self.all(c).count == whole.filter { $0.t >= keys[2] - 0.001 }.count)
        #expect(v.cursor("cam", at: began - 100) == nil)
        // long after the last picture: the last complete picture is offered, and its time says how long ago that was
        let late = try #require(v.cursor("cam", at: began + 5000))
        #expect(late.key && abs(late.t - (keys.last ?? 0)) < 0.001)
    }

    @Test("playing runs on from one file into the next; a file that was cut short ends there and the next is still found")
    func acrossFiles() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        let began = rig.time
        rig.feed(v, count: 100); v.close()
        rig.advance(2)
        rig.feed(v, count: 100); v.close()
        let files = v.files("cam")
        try #require(files.count == 2)
        #expect(Self.all(try #require(v.cursor("cam", at: began))).count == 200)
        // the first file loses its tail, as a power cut would leave it
        let size = files[0].bytes
        let fh = try FileHandle(forWritingTo: files[0].url)
        try fh.truncate(atOffset: UInt64(size - 1000)); try fh.close()
        let got = Self.all(try #require(v.cursor("cam", at: began)))
        #expect(got.count > 100 && got.count < 200)
        #expect(got.last.map { abs($0.t - (began + 100 * 0.04 + 2 + 99 * 0.04)) < 0.1 } == true)
    }

    @Test("a viewer who catches up with the present carries on as more is written")
    func growing() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        let began = rig.time
        let keys1 = rig.feed(v, count: 100); v.drain()
        let c = try #require(v.cursor("cam", at: began))
        var seen = 1
        while c.advance() { seen += 1 }
        #expect(seen > 0 && seen <= 100 && keys1 > 0)
        rig.feed(v, count: 100); v.close()
        while c.advance() { seen += 1 }
        #expect(seen == 200)
    }

    @Test("files that are not ours, or are damaged, are turned away without harm")
    func rubbish() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        let began = rig.time
        rig.feed(v, count: 100); v.close()
        let f = try #require(v.files("cam").first)
        let good = try Data(contentsOf: f.url)
        func with(_ d: Data) -> VaultCursor? {
            try? d.write(to: f.url)
            return VaultCursor(files: [f], at: began + 0.01)
        }
        #expect(with(Data()) == nil)
        #expect(with(Data(repeating: 0xff, count: 5000)) == nil)
        #expect(with(good.prefix(40)) == nil)
        // every byte of the first piece's header spoiled in turn: read to the end each time, never a crash
        let head = try #require(VaultCursor.header(try FileHandle(forReadingFrom: { try? good.write(to: f.url); return f.url }())))
        for i in stride(from: Int(head.end), to: Int(head.end) + 200, by: 1) {
            var bad = good
            bad[i] = bad[i] ^ 0xff
            if let c = with(bad) { _ = Self.all(c) }
        }
        // and of the file's own header
        for i in stride(from: 0, to: Int(head.end), by: 7) {
            var bad = good
            bad[i] = 0xff
            if let c = with(bad) { _ = Self.all(c) }
        }
        #expect(with(good).map { Self.all($0).count } == 100)
    }

    @Test("the stretches recorded are told apart: a break in the recording shows as a break, and the file being written counts as far as it has got")
    func stretches() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        let began = rig.time
        rig.feed(v, count: 250)                       // ten seconds
        rig.advance(1000)                             // the camera is away
        let again = rig.time
        rig.feed(v, count: 250); v.drain()
        let s = v.spans("cam", from: began - 1, to: rig.time + 1)
        try #require(s.count == 2)
        #expect(abs(s[0].start - began) < 0.5 && abs(s[0].end - (began + 10)) < 1)
        #expect(abs(s[1].start - again) < 0.5 && abs(s[1].end - (again + 10)) < 1)
        // only what lies in the time asked about
        #expect(v.spans("cam", from: again - 5, to: rig.time + 1).count == 1)
        #expect(v.spans("cam", from: began - 100, to: began - 1).isEmpty)
        #expect(v.spans("nobody", from: 0, to: rig.time + 1).isEmpty)
        // the same as rows, a file each, with the file's size
        let p = v.pieces("cam", from: began - 1, to: rig.time + 1)
        try #require(p.count == 2)
        #expect(p[0].start == s[0].start && p[0].end == s[0].end && p[1].start == s[1].start && p[1].end == s[1].end)
        #expect(p[0].bytes > 0 && p[0].bytes == v.files("cam").first?.bytes)
        #expect(v.pieces("cam", from: began - 100, to: began - 1).isEmpty && v.pieces("nobody", from: 0, to: rig.time + 1).isEmpty)
        v.close()
        #expect(v.spans("cam", from: began - 1, to: rig.time + 1).count == 2)
    }

    @Test("a file that was begun and holds no pictures is passed over, looking back and playing on; the reach of the recording is told")
    func emptyFile() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        let began = rig.time
        rig.feed(v, count: 100)                       // four seconds
        v.close()
        let f = try #require(v.files("cam").first)
        let whole = try Data(contentsOf: f.url)
        let fh = try FileHandle(forReadingFrom: f.url)
        let head = Int(try #require(VaultCursor.header(fh)).end)
        try fh.close()
        let dir = f.url.deletingLastPathComponent()
        let empty = dir.appendingPathComponent("empty.mp4"), later = dir.appendingPathComponent("later.mp4")
        try whole.prefix(head).write(to: empty)
        try whole.write(to: later)
        let files = [f, Vault.File(camera: f.camera, start: f.start + 100, url: empty, bytes: Int64(head)),
                     Vault.File(camera: f.camera, start: f.start + 200, url: later, bytes: f.bytes)]
        // a moment inside the empty file is answered from the file before it, and is known to lie well past its end
        let c = try #require(VaultCursor(files: Array(files.prefix(2)), at: f.start + 101))
        #expect(c.key && c.t < began + 4)
        #expect(abs(c.reach - (began + 4)) < 0.1)
        while c.advance() {}                          // the empty file is the newest: the end, quietly
        // playing on from the first file steps over the empty one into the one after
        let all = Self.all(try #require(VaultCursor(files: files, at: began)))
        #expect(all.count == 200)
        #expect((all.last?.t ?? 0) > f.start + 200)
        // an empty file alone gives nothing
        #expect(VaultCursor(files: [files[1]], at: f.start + 500) == nil)
    }

    @Test("whole pieces taken from the middle of a recording make a file that reads back: the same pictures, counted from nought, the sound moved with them")
    func wholePieces() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v, sound: AudioFormat(kind: .pcma, rate: 8000, channels: 1))
        let began = rig.time
        rig.feed(v, count: 400, sound: true)
        v.close()
        let whole = Self.all(try #require(v.cursor("cam", at: began)))
        let keys = whole.filter { $0.key }.map { $0.t }
        try #require(keys.count >= 3)
        let c = try #require(v.cursor("cam", at: keys[1] + 0.01))
        let begin = try #require(c.beginning())
        #expect(VaultCursor.soundScale(begin) == 8000)
        var clip = begin, seq: UInt32 = 0, move: Int64 = 0, first = true, stoodAt = [UInt64]()
        repeat {
            let p = try #require(c.whole(sequence: seq, shift: { stood in if first { move = -Int64(stood); first = false }; stoodAt.append(stood); return move }, soundScale: 8000))
            clip.append(p.data); seq += 1
        } while c.nextPiece()
        #expect((stoodAt.first ?? 0) > 0)                                       // it did come from the middle
        let url = rig.dir.appendingPathComponent("clip.mp4")
        try clip.write(to: url)
        let back = Self.all(try #require(VaultCursor(files: [Vault.File(camera: "cam", start: 1000, url: url, bytes: Int64(clip.count))], at: 1000)))
        let want = whole.filter { $0.t >= keys[1] - 0.001 }
        #expect(back.count == want.count && back.map { $0.nals } == want.map { $0.nals })
        #expect(abs((back.first?.t ?? 0) - 1000) < 0.001)                       // its time starts from nought
        #expect(abs(((back.last?.t ?? 0) - 1000) - ((want.last?.t ?? 0) - keys[1])) < 0.01)
        // a file with no sound says so
        #expect(VaultCursor.soundScale(Data(begin.prefix(200))) == 0)
    }

    @Test("the sound kept beside the pictures is read back from any moment: every byte or frame, in order, none twice", arguments: [AudioFormat.Kind.pcma, .aac])
    func soundBack(kind: AudioFormat.Kind) throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        let f = AudioFormat(kind: kind, rate: kind == .aac ? 24000 : 8000, channels: 1)       // near enough 25 lots a second either way
        VaultTests.start(v, sound: f)
        let began = rig.time
        // 25 pictures a second for 16 s; sound numbered so that what comes back can be checked
        var sent = [Data](), rtp: UInt32 = 0, n = 0, i = 0
        while !Rig.isKey(Rig.clip.frames[i % Rig.clip.frames.count]) { i += 1 }
        for _ in 0..<400 {
            let au = Rig.clip.frames[i % Rig.clip.frames.count]; i += 1
            v.append("cam", au, key: Rig.isKey(au), rtp: rtp)
            let d = kind == .aac ? Data([UInt8(n & 255), UInt8(n >> 8), 7] + [UInt8](repeating: 1, count: 20 + n % 9))
                                 : Data((0..<320).map { UInt8(truncatingIfNeeded: n * 320 + $0) })
            v.appendAudio("cam", d); sent.append(d); n += 1
            rtp &+= 3600; rig.advance(0.04)
        }
        v.close()
        let all = try #require(VaultSound(v, "cam", at: began))
        #expect(all.format == f)
        let whole = all.next(until: rig.time + 5)
        // the last pictures and their sound may still have been in hand when it was closed; all the rest is there
        if kind == .aac {
            #expect(whole.count > 300 && whole == Array(sent.prefix(whole.count)))
        } else {
            let joined = whole.reduce(Data(), +), want = sent.reduce(Data(), +)
            #expect(joined.count > 300 * 320 && joined == want.prefix(joined.count))
            #expect(whole.allSatisfy { $0.count <= 160 })
        }
        #expect(all.next(until: rig.time + 5).isEmpty)                          // nothing comes twice
        // from the middle: only what belongs after the moment, and only as its time comes
        let mid = try #require(VaultSound(v, "cam", at: began + 8))
        let first = mid.next(until: began + 9), rest = mid.next(until: rig.time + 5)
        let got = (first + rest).reduce(0) { $0 + $1.count }, total = whole.reduce(0) { $0 + $1.count }
        #expect(!first.isEmpty && !rest.isEmpty)
        #expect(Double(got) > Double(total) * 0.35 && Double(got) < Double(total) * 0.6)
        if kind == .pcma { #expect(abs(first.reduce(0) { $0 + $1.count } - 8000) < 2500) }
        #expect((first + rest).last == whole.last)
        // nothing recorded then, or a recording with no sound: no reader
        #expect(VaultSound(v, "cam", at: began - 100) == nil)
        #expect(VaultSound(v, "cam", at: rig.time + 100) == nil)
        let quiet = Rig(); defer { quiet.clean() }
        let q = quiet.vault(); VaultTests.start(q)
        let t0 = quiet.time; quiet.feed(q, count: 100); q.close()
        #expect(VaultSound(q, "cam", at: t0) == nil)
    }

    @Test("a camera whose clock runs slow or fast stays with the true time: its pictures are never far from when they came", arguments: [3564, 3636, 2647, 5000] as [UInt32])
    func cameraClock(step: UInt32) throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        var n = 0
        while !Rig.isKey(Rig.clip.frames[n]) { n += 1 }
        var came = [Double]()                         // when each complete picture came
        for i in 0..<4500 {                           // three minutes; the camera's clock a hundredth out, or far out
            let au = Rig.clip.frames[(n + i) % Rig.clip.frames.count]
            if Rig.isKey(au) { came.append(rig.time) }
            v.append("cam", au, key: Rig.isKey(au), rtp: rig.rtp)
            rig.rtp &+= step; rig.advance(0.04)
        }
        v.close()
        let keys = Self.all(try #require(v.cursor("cam", at: came[0]))).filter { $0.key }.map { $0.t }
        try #require(keys.count == came.count && keys.count > 20)
        let off = zip(keys, came).map { abs($0 - $1) }
        // once the recorder has the measure of the camera's clock (and never a second out, even before)
        let settled = off.dropFirst(off.count / 3)
        #expect((settled.max() ?? 9) < 0.15, "furthest from the true time: \(settled.max() ?? 9) s")
        #expect((off.max() ?? 9) < 0.2, "furthest at the start: \(off.max() ?? 9) s")
        #expect(zip(keys, keys.dropFirst()).allSatisfy { $1 > $0 })
    }
}

extension VaultCursor: Equatable {
    public static func == (a: VaultCursor, b: VaultCursor) -> Bool { a === b }
}
