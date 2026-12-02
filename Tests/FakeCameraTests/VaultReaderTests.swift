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
}

extension VaultCursor: Equatable {
    public static func == (a: VaultCursor, b: VaultCursor) -> Bool { a === b }
}
