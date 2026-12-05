// XCTest comes with Xcode only. With the command-line tools alone these tests are left out so that the
// swift-testing suites (Tests/FakeCameraTests) can still build and run.
#if canImport(XCTest)
import XCTest
@testable import CamKit

/// Taking one file out of a zip archive by reading only its end, its list and that file.
final class ZipTests: XCTestCase {
    /// "line 0 of the test, 0\n" and so on, 400 lines: 9457 bytes, and below it the same deflated by zlib (level 9,
    /// its own code books) and a short text deflated with the fixed code books.
    static let text = [UInt8]((0..<400).map { "line \($0 % 37) of the test, \($0 * $0 % 101)\n" }.joined().utf8)
    static let deflated = [UInt8](Data(base64Encoded: "lZpBjuQ2DEX3c4o6QBb+lC3LB+pgAgySRfr+CIISFRT9H+BsiYZKtPXIJ7p//fHn12t7/fX76/vn1+v76+/v317bj1//RvUZ1Tsan9H9HW2f0esd3csK/R0+PsNxvMP9M9zmX5/lB+fa4zPc50auz/CYu1ZJUVsmWbKMjNc824yXTPuY8ZLrNZNSTTbXKdkec/8q6Y5zxku+kYmVhI+5nygJX3OdKPm2jJd8x3wOUfKNuc8o+Z55PEq+mq8rSr5nrl/yjZjxku+Z+yz5tvk8W813rtNKvkfGS77Kg1zyPef+W8l3n++31XxzPyXfMdcv2zy6Za1tFrZuYRuHpa0flrb99LTJ0qbT0nZY2K7uYRvDszbCs3YOz9rZPWsrfsA6HX73hH0OyOuyT6GiJkJNHrV8IxW1fIEVtXzfFbXuSWtAWh69Slqe1EqagLRFgoCch6QtMncg+QDyu68Umy8sgjrky1bzVW73RfHwNbT7knv6Cj18Qb+g/m/QLwT9JaAfNehfO/S7A/pjh356UgMe0LEv3+ArbekDN9q6py1to9KWclJpuzxsu4dNnrXNoyZP2g4tzXOWG2+QaOUsH8yto12es3zwt44my9l/L9YfBPAq0CqwKpAqcCpQKjAqECqBUAmESiBUAqESCJVAqARCJRAqgVAJhCpAqAKEKqDMBwhVgFAFCFWAUD1ta6sNXt6pNt9kK23ZlBs08Rtt8rSlJFTaDg9bKgiZlRcc8CrQKrAqkCpwKlAqMCovVAKhEgiV4F0IhEogVPJCJRAqwckTCJVAqAKEKkConpK2yAShChCqAKF6fFUD0pZTbb7SVdSyMjaopDfUThBIQm141sI3tmVWvsmAV4FWgVWBVIFTkVKBUYFQCYRKIFQCzxAIlbxQyQuVvFDJC5W8UMkLVXihChCqp+bYwBx3UMcO7jhAHtd7raAFgLbDTS1PWQXtgp62znDzR76CNgC0BKqClgCSWcGkCqqBLx5gVSBV4FRQ+MCoQKgEQiUQKkGZFwiVQKgEQiUQqqdtbbVBL1QBQhUgVE+nImuKAkIVXqgChCpAWG5TkfCsLafavD3dpiJwW1vrNP+7N9aGZy3zurHmL2uAGsz6T39X8z1t+Lta9zMRT1qePTAqECqBUAmE6ilpi0wQKoFQCYTq8VUNSFuzdRCqAKF6OutfFReEKkCoAoQq4CJeWTtgAhk066e72oC7GvS17Ke3u1o24ArbgMbW/bB/mRX4A8xvvJ14q/JS5Z3KK5U3Ki9U8kIlEKqn5tjAHHdQxw7uOPQ/Z48BoO1wU8sDFiBUAUIVIFQBQhUgVAFCFTBavs1E4KPacqoNbmSCGxxN0ZsvaBW0gFF/FszKWRZYMiu4D8P3CN8cwKpAqsCpnrW1bIJeqARCJRCqp1ORNUUBoZIXKoFQPf2otj7CgVAFCFWAUAUIVYBQBQhVgFCFF6qAD6Y31GjWf8JdDXragLtah5kIkJYn8NbRYNgvT9oyK5hUPSItuQSrAqkCp3p4VfOkrdk6CJVAqJ7O+te3ARAqgVAJhOrpP4scMIEMmvXTXW3AXQ362hpQkFAFCFWAUAX8M9CNtg4Gefz4Bw==")!)
    static let hello = [UInt8]("hello hello hello hello".utf8), helloFixed = [UInt8](Data(base64Encoded: "y0jNyclXyEAnAQ==")!)

    func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }

    /// A zip archive of files given as (name, method, the bytes as packed, the bytes as they really are). `big`
    /// writes it the zip64 way: the figures in the extra pieces, and the two zip64 pieces before the ending.
    func archive(_ files: [(String, Int, [UInt8], [UInt8])], big: Bool = false, note: [UInt8] = [], padHeadings: Int = 0) -> [UInt8] {
        var out = [UInt8](), list = [UInt8]()
        for (name, method, packed, plain) in files {
            let at = out.count, n = [UInt8](name.utf8), crc = Int(Zip.crc32(plain))
            // a file's own heading may carry extra bytes the list does not: its length must be read, not guessed
            out += le(0x04034b50, 4) + le(20, 2) + le(0, 2) + le(method, 2) + le(0, 4) + le(crc, 4) + le(packed.count, 4) + le(plain.count, 4) + le(n.count, 2) + le(padHeadings, 2) + n + [UInt8](repeating: 7, count: padHeadings) + packed
            let extra = big ? le(1, 2) + le(24, 2) + le(plain.count, 8) + le(packed.count, 8) + le(at, 8) : []
            list += le(0x02014b50, 4) + le(20, 2) + le(20, 2) + le(0, 2) + le(method, 2) + le(0, 4) + le(crc, 4)
            list += le(big ? 0xffffffff : packed.count, 4) + le(big ? 0xffffffff : plain.count, 4) + le(n.count, 2) + le(extra.count, 2) + le(0, 2) + le(0, 8) + le(big ? 0xffffffff : at, 4) + n + extra
        }
        let listAt = out.count
        out += list
        if big {
            let at64 = out.count
            out += le(0x06064b50, 4) + le(44, 8) + le(45, 2) + le(45, 2) + le(0, 8) + le(files.count, 8) + le(files.count, 8) + le(list.count, 8) + le(listAt, 8)
            out += le(0x07064b50, 4) + le(0, 4) + le(at64, 8) + le(1, 4)
        }
        out += le(0x06054b50, 4) + le(0, 4) + le(big ? 0xffff : files.count, 2) + le(big ? 0xffff : files.count, 2) + le(big ? 0xffffffff : list.count, 4) + le(big ? 0xffffffff : listAt, 4) + le(note.count, 2) + note
        return out
    }

    func testDeflatedBytesAreMadeWholeAgain() {
        XCTAssertEqual(Self.text.count, 9457)
        XCTAssertEqual(Inflate.inflate(Self.deflated, size: Self.text.count), Self.text)                // code books of its own
        XCTAssertEqual(Inflate.inflate(Self.helloFixed, size: Self.hello.count), Self.hello)            // the fixed code books
        XCTAssertEqual(Inflate.inflate(Self.deflated, size: Self.text.count + 100), Self.text)          // room to spare is no fault
        // bytes kept as they are: one last block of 5, its length and the length's opposite
        XCTAssertEqual(Inflate.inflate([1, 5, 0, 0xfa, 0xff, 1, 2, 3, 4, 5], size: 5), [1, 2, 3, 4, 5])
        XCTAssertEqual(Inflate.inflate([1, 0, 0, 0xff, 0xff], size: 0), [])
        // more than there is room for, cut short, damaged, or not deflate at all: never a crash, never a guess
        XCTAssertNil(Inflate.inflate(Self.deflated, size: Self.text.count - 1))
        XCTAssertNil(Inflate.inflate(Array(Self.deflated.dropLast(20)), size: Self.text.count))
        XCTAssertNil(Inflate.inflate([1, 5, 0, 0xfb, 0xff, 1, 2, 3, 4, 5], size: 5))
        XCTAssertNil(Inflate.inflate([1, 5, 0, 0xfa, 0xff, 1, 2], size: 5))
        XCTAssertNil(Inflate.inflate([7, 0, 0], size: 10))                                             // a kind of block there is not
        XCTAssertNil(Inflate.inflate([], size: 10))
        XCTAssertNil(Inflate.inflate(Self.deflated, size: -1))
        var bad = Self.deflated
        for i in stride(from: 3, to: bad.count, by: 97) {
            bad[i] ^= 0x5a
            if let o = Inflate.inflate(bad, size: Self.text.count) { XCTAssertNotEqual(Zip.crc32(o), Zip.crc32(Self.text)) }
            bad[i] ^= 0x5a
        }
        for seed in 0..<50 { _ = Inflate.inflate((0..<300).map { UInt8(truncatingIfNeeded: ($0 &* 31 &+ seed &* 97) ^ ($0 >> 2)) }, size: 5000) }
    }

    func testTheSumAZipKeeps() {
        XCTAssertEqual(Zip.crc32([UInt8]("123456789".utf8)), 0xcbf43926)
        XCTAssertEqual(Zip.crc32(Self.text), 5244164)
        XCTAssertEqual(Zip.crc32([]), 0)
    }

    func testOneFileIsReadOutOfAnArchiveByItsEndItsListAndItsOwnBytes() throws {
        let other = [UInt8](repeating: 9, count: 50_000)
        for big in [false, true] {
            let a = archive([("first/other.bin", 0, other, other), ("runtimes/linux-x64/native/lib.so", 8, Self.deflated, Self.text), ("hello.txt", 8, Self.helloFixed, Self.hello), ("plain.txt", 0, Self.hello, Self.hello)],
                            big: big, note: [UInt8]("a note".utf8), padHeadings: 11)
            let tail = Array(a.suffix(600))
            var asked = [(Int, Int)]()
            let read: (Int, Int) -> [UInt8]? = { from, count in asked.append((from, count)); return Array(a[from..<(from + count)]) }
            XCTAssertEqual(try Zip.file(named: "runtimes/linux-x64/native/lib.so", tail: tail, total: a.count, read: read).get(), Self.text, "zip64 \(big)")
            // the heading and the packed bytes were asked for and nothing else: the list was in the end already read
            XCTAssertEqual(asked.count, 2)
            XCTAssertEqual(asked.first?.1, 30); XCTAssertEqual(asked.last?.1, Self.deflated.count)
            XCTAssertLessThan(asked.reduce(0) { $0 + $1.1 }, 2000)
            XCTAssertEqual(try Zip.file(named: "plain.txt", tail: tail, total: a.count, read: read).get(), Self.hello)
            XCTAssertEqual(try Zip.file(named: "hello.txt", tail: tail, total: a.count, read: read).get(), Self.hello)
            // with only the ending in hand the list is asked for too
            asked = []
            XCTAssertEqual(try Zip.file(named: "first/other.bin", tail: Array(a.suffix(big ? 110 : 28)), total: a.count, read: read).get(), other)
            XCTAssertEqual(asked.count, 3)
            // names are matched whole
            XCTAssertThrowsError(try Zip.file(named: "lib.so", tail: tail, total: a.count, read: read).get()) { XCTAssertTrue("\($0)".contains("not in the archive")) }
            XCTAssertThrowsError(try Zip.file(named: "runtimes/linux-x64/native/lib.so", tail: tail, total: a.count, most: 9000, read: read).get()) { XCTAssertTrue("\($0)".contains("larger")) }
            // reading that fails, or gives too little, is a plain failure
            XCTAssertThrowsError(try Zip.file(named: "first/other.bin", tail: tail, total: a.count, read: { _, _ in nil }).get())
            XCTAssertThrowsError(try Zip.file(named: "first/other.bin", tail: tail, total: a.count, read: { f, c in Array(a[f..<(f + c - 1)]) }).get())
            let d = try XCTUnwrap(Zip.directory(tail: tail, total: a.count))
            let e = Zip.entries(Array(a[d.at..<(d.at + d.size)]))
            XCTAssertEqual(e.map { $0.name }, ["first/other.bin", "runtimes/linux-x64/native/lib.so", "hello.txt", "plain.txt"])
            XCTAssertEqual(e[1], Zip.Entry(name: "runtimes/linux-x64/native/lib.so", method: 8, packed: Self.deflated.count, size: Self.text.count, crc: 5244164, at: 30 + 15 + 11 + 50_000))
        }
    }

    func testFiguresAsLargeAsANumberCanBeAreRefusedAndStopNothing() {
        // a zip64 ending inside the tail whose list is said to begin at the largest number there is
        let most = 0x7fff_ffff_ffff_ffff
        var z64 = le(0x0606_4b50, 4) + le(44, 8) + le(45, 2) + le(45, 2) + le(0, 4) + le(0, 4) + le(1, 8) + le(1, 8) + le(1, 8) + le(most, 8)
        z64 += le(0x0706_4b50, 4) + le(0, 4) + le(0, 8) + le(1, 4)
        z64 += le(0x0605_4b50, 4) + le(0, 2) + le(0, 2) + le(0xffff, 2) + le(0xffff, 2) + le(0xffff_ffff, 4) + le(0xffff_ffff, 4) + le(0, 2)
        XCTAssertNil(Zip.directory(tail: z64, total: z64.count))
        // the pointer to the zip64 ending is itself the largest number
        var far = le(0x0706_4b50, 4) + le(0, 4) + le(most, 8) + le(1, 4)
        far += le(0x0605_4b50, 4) + le(0, 2) + le(0, 2) + le(0xffff, 2) + le(0xffff, 2) + le(0xffff_ffff, 4) + le(0xffff_ffff, 4) + le(0, 2)
        XCTAssertNil(Zip.directory(tail: far, total: far.count))
        // a file in the list said to begin there
        var a = archive([("lib.so", 0, Self.text, Self.text)], big: true)
        let name = Array("lib.so".utf8)
        for i in 0..<(a.count - 46) where a[i] == 0x50 && a[i + 1] == 0x4b && a[i + 2] == 1 && a[i + 3] == 2 {
            // the zip64 extra piece after the name: its last eight bytes are where the file begins
            let extra = i + 46 + name.count, n = Int(a[i + 30]) | Int(a[i + 31]) << 8
            if n >= 12 { a.replaceSubrange((extra + n - 8)..<(extra + n), with: le(most, 8)) }
        }
        if case .success = Zip.file(named: "lib.so", tail: Array(a.suffix(300)), total: a.count, read: { f, c in f >= 0 && c >= 0 && c <= a.count && f <= a.count - c ? Array(a[f..<(f + c)]) : nil }) { XCTFail("taken") }
    }

    func testADamagedArchiveIsRefused() throws {
        let a = archive([("lib.so", 8, Self.deflated, Self.text), ("s.txt", 0, Self.hello, Self.hello)])
        func take(_ b: [UInt8], _ name: String = "lib.so") -> Result<[UInt8], Zip.Problem> { Zip.file(named: name, tail: Array(b.suffix(300)), total: b.count) { f, c in f + c <= b.count ? Array(b[f..<(f + c)]) : nil } }
        XCTAssertEqual(try take(a).get(), Self.text)
        // one byte of the file changed: it is no longer what the archive says it holds, whatever it unpacks to
        var b = a; b[30 + 6 + 700] ^= 1
        XCTAssertThrowsError(try take(b).get())
        var s = a; s[30 + 6 + Self.deflated.count + 30 + 5 + 3] ^= 1    // in the text that is kept as it is
        XCTAssertThrowsError(try take(s, "s.txt").get()) { XCTAssertTrue("\($0)".contains("does not unpack")) }
        // the heading's mark spoiled; the ending missing; not a zip at all; a list that points outside the archive
        var h = a; h[0] = 0
        XCTAssertThrowsError(try take(h).get())
        XCTAssertNil(Zip.directory(tail: Array(a.dropLast(1).suffix(200)), total: a.count - 1))
        XCTAssertNil(Zip.directory(tail: [UInt8](repeating: 0x50, count: 500), total: 500))
        XCTAssertNil(Zip.directory(tail: [], total: 0))
        var far = a; far[a.count - 6] = 0xff; far[a.count - 5] = 0xff; far[a.count - 4] = 0x7f
        XCTAssertNil(Zip.directory(tail: Array(far.suffix(100)), total: far.count))
        XCTAssertNil(Zip.heading([1, 2, 3]))
        XCTAssertEqual(Zip.entries([1, 2, 3]), [])
        // a way of packing that is not known
        let odd = archive([("x", 12, Self.hello, Self.hello)])
        XCTAssertThrowsError(try take(odd, "x").get()) { XCTAssertTrue("\($0)".contains("not known")) }
    }
}
#endif
