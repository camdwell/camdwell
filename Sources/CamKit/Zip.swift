import Foundation

/// Taking ONE file out of a zip archive without having the whole archive: the detection library is 11 MB inside a
/// package of 160 MB. A zip ends with a list of what is in it and where; so the end is read first, then the list,
/// then only the bytes of the file wanted. Everything here works on plain bytes, with the reading handed in, so it
/// can be tested with a small archive made in the test.
///
/// Zip64 (archives or files over 4 GB, or more than 65535 files) is understood. Files that are stored as they are
/// (method 0) or deflated (method 8) can be taken out; nothing else is ever used in the packages meant here.
public enum Zip {
    /// One file in the archive, from the list at its end.
    public struct Entry: Equatable {
        public var name: String
        public var method: Int
        public var packed: Int          // bytes in the archive
        public var size: Int            // bytes once unpacked
        public var crc: UInt32
        public var at: Int              // where its own heading begins in the archive
    }

    public struct Problem: Error, Equatable, CustomStringConvertible {
        public let description: String
        public init(_ why: String) { description = why }
    }

    /// How many of the last bytes of an archive to read first: the ending (22 bytes), the longest note that may
    /// follow it (65535), and the two zip64 pieces that may come before it (20 and 56).
    public static let tailLength = 22 + 65535 + 20 + 56

    static func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    static func u32(_ b: [UInt8], _ i: Int) -> Int { u16(b, i) | u16(b, i + 2) << 16 }
    static func u64(_ b: [UInt8], _ i: Int) -> Int? {
        let hi = u32(b, i + 4)
        return hi < 0x8000_0000 ? u32(b, i) | hi << 32 : nil
    }

    /// Where the list of files is, from the last bytes of the archive (`tail`, which ends where the archive ends)
    /// and the archive's whole length. nil when this is not the end of a zip archive.
    public static func directory(tail: [UInt8], total: Int) -> (at: Int, size: Int)? {
        guard tail.count >= 22, total >= tail.count else { return nil }
        let base = total - tail.count                       // where `tail` begins in the archive
        // the ending is looked for from the back: its mark, and a note after it that reaches exactly to the end
        var i = tail.count - 22
        while i >= 0 {
            if tail[i] == 0x50, tail[i + 1] == 0x4b, tail[i + 2] == 0x05, tail[i + 3] == 0x06, i + 22 + u16(tail, i + 20) == tail.count { break }
            i -= 1
        }
        guard i >= 0 else { return nil }
        var size = u32(tail, i + 12), at = u32(tail, i + 16)
        if size == 0xffff_ffff || at == 0xffff_ffff || u16(tail, i + 10) == 0xffff {
            // zip64: a pointer just before the ending says where the real figures are
            let p = i - 20
            guard p >= 0, u32(tail, p) == 0x0706_4b50, let where64 = u64(tail, p + 8) else { return nil }
            let r = where64 - base
            guard r >= 0, r <= tail.count - 56, u32(tail, r) == 0x0606_4b50, let s = u64(tail, r + 40), let a = u64(tail, r + 48) else { return nil }
            size = s; at = a
        }
        guard at >= 0, size >= 0, size <= total, at <= total - size else { return nil }       // never added: the figures can be as large as a number can be
        return (at, size)
    }

    /// The files in the archive, from the bytes of its list.
    public static func entries(_ d: [UInt8]) -> [Entry] {
        var found = [Entry](), i = 0
        while i + 46 <= d.count, u32(d, i) == 0x0201_4b50 {
            let n = u16(d, i + 28), m = u16(d, i + 30), k = u16(d, i + 32)
            guard i + 46 + n + m + k <= d.count else { break }
            var e = Entry(name: String(decoding: d[(i + 46)..<(i + 46 + n)], as: UTF8.self), method: u16(d, i + 10),
                          packed: u32(d, i + 20), size: u32(d, i + 24), crc: UInt32(u32(d, i + 16)), at: u32(d, i + 42))
            // zip64: figures too large for their places are in an extra piece, in this order, only those that are too large
            var x = i + 46 + n
            let end = x + m
            var whole = true
            while x + 4 <= end {
                let id = u16(d, x), len = u16(d, x + 2)
                guard x + 4 + len <= end else { break }
                if id == 1 {
                    var p = x + 4
                    func next() -> Int? { guard p + 8 <= x + 4 + len, let v = u64(d, p) else { return nil }; p += 8; return v }
                    if e.size == 0xffff_ffff { if let v = next() { e.size = v } else { whole = false } }
                    if e.packed == 0xffff_ffff { if let v = next() { e.packed = v } else { whole = false } }
                    if e.at == 0xffff_ffff { if let v = next() { e.at = v } else { whole = false } }
                }
                x += 4 + len
            }
            if whole { found.append(e) }
            i += 46 + n + m + k
        }
        return found
    }

    /// The length of a file's own heading, from its first 30 bytes: the file's bytes begin that far after `at`.
    public static func heading(_ b: [UInt8]) -> Int? {
        guard b.count >= 30, u32(b, 0) == 0x0403_4b50 else { return nil }
        return 30 + u16(b, 26) + u16(b, 28)
    }

    /// A file's bytes as they are in the archive, made whole again and checked against the length and the sum
    /// (CRC-32) the archive gives for it.
    public static func unpack(_ e: Entry, _ packed: [UInt8]) -> Result<[UInt8], Problem> {
        guard packed.count == e.packed, e.size >= 0 else { return .failure(.init("the file in the archive is not whole")) }
        let out: [UInt8]
        switch e.method {
        case 0: out = packed
        case 8:
            guard let o = Inflate.inflate(packed, size: e.size) else { return .failure(.init("the file in the archive could not be unpacked")) }
            out = o
        default: return .failure(.init("the file in the archive is packed in a way that is not known here (\(e.method))"))
        }
        guard out.count == e.size, crc32(out) == e.crc else { return .failure(.init("the file in the archive does not unpack to what the archive says it holds")) }
        return .success(out)
    }

    /// The whole of it: the file called `name`, out of an archive of `total` bytes of which `tail` is the end.
    /// `read` gives `count` bytes of the archive from `from` on, or nil when it cannot. `most` is the largest file
    /// that will be unpacked: an archive can claim any size.
    public static func file(named name: String, tail: [UInt8], total: Int, most: Int = 200 << 20, read: (_ from: Int, _ count: Int) -> [UInt8]?) -> Result<[UInt8], Problem> {
        guard let d = directory(tail: tail, total: total) else { return .failure(.init("this is not a zip archive")) }
        let base = total - tail.count
        func part(_ from: Int, _ count: Int) -> [UInt8]? {
            guard from >= 0, count >= 0, count <= total, from <= total - count else { return nil }
            if from >= base { return Array(tail[(from - base)..<(from - base + count)]) }        // already in hand
            guard let b = read(from, count), b.count == count else { return nil }
            return b
        }
        guard d.size <= 64 << 20, let list = part(d.at, d.size) else { return .failure(.init("the archive's list of files could not be read")) }
        guard let e = entries(list).first(where: { $0.name == name }) else { return .failure(.init("the file wanted is not in the archive: \(name)")) }
        guard e.size <= most, e.packed <= most else { return .failure(.init("the file in the archive is larger than it can be")) }
        guard let h = part(e.at, 30), let skip = heading(h) else { return .failure(.init("the file's place in the archive could not be read")) }
        guard skip <= total - e.at, let packed = part(e.at + skip, e.packed) else { return .failure(.init("the file could not be read out of the archive")) }
        return unpack(e, packed)
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    /// CRC-32, the sum a zip archive keeps for each file.
    public static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xffff_ffff
        crcTable.withUnsafeBufferPointer { t in for b in bytes { c = t[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) } }
        return c ^ 0xffff_ffff
    }
}

/// Undoing "deflate", the packing zip archives use (RFC 1951). Written out here, in the plain way of zlib's own
/// example `puff.c`, so that the server needs no other library for it and does the same on Linux and on a Mac.
/// What comes out is always checked afterwards, by the archive's CRC-32 and by a SHA-256 written down in Camdwell.
public enum Inflate {
    private static let lengthBase: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceExtra: [Int] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let order: [Int] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    /// A code book: how many codes there are of each length, and the symbols in the order of their codes.
    private struct Book {
        var count = [Int](repeating: 0, count: 16)
        var symbol: [Int]
        /// More than 0 when some codes are left without a symbol; nil when there are more symbols than codes.
        var left = 0
        init?(_ lengths: ArraySlice<Int>) {
            symbol = [Int](repeating: 0, count: lengths.count)
            for l in lengths { count[l] += 1 }
            if count[0] == lengths.count { left = 0; return }           // no codes at all: decoding will fail if one is asked for
            var room = 1
            for l in 1...15 { room <<= 1; room -= count[l]; if room < 0 { return nil } }
            var offset = [Int](repeating: 0, count: 16)
            for l in 1..<15 { offset[l + 1] = offset[l] + count[l] }
            for (s, l) in lengths.enumerated() where l != 0 { symbol[offset[l]] = s; offset[l] += 1 }
            left = room
        }
    }

    /// The packed bytes, read a few bits at a time from the low end of each byte.
    private struct Bits {
        let p: UnsafeBufferPointer<UInt8>
        var i = 0
        var hold: UInt32 = 0
        var held = 0
        var bad = false

        mutating func take(_ need: Int) -> Int {
            var v = hold
            while held < need {
                guard i < p.count else { bad = true; return 0 }
                v |= UInt32(p[i]) << UInt32(held); i += 1; held += 8
            }
            hold = v >> UInt32(need); held -= need
            return Int(v & ((1 << UInt32(need)) - 1))
        }

        mutating func symbol(_ count: UnsafeBufferPointer<Int>, _ symbols: UnsafeBufferPointer<Int>) -> Int {
            var code = 0, first = 0, index = 0
            for l in 1...15 {
                code |= take(1)
                let c = count[l]
                if code - c < first { let s = index + (code - first); return s < symbols.count ? symbols[s] : { bad = true; return 0 }() }
                index += c; first += c; first <<= 1; code <<= 1
            }
            bad = true
            return 0
        }
    }

    private static let fixed: (Book, Book) = {
        let l = [Int](repeating: 8, count: 144) + [Int](repeating: 9, count: 112) + [Int](repeating: 7, count: 24) + [Int](repeating: 8, count: 8)
        return (Book(l[...])!, Book([Int](repeating: 5, count: 30)[...])!)
    }()

    /// The bytes that were packed into `src`, which must come to no more than `size`. nil when `src` is not one
    /// whole, well-made deflate stream, or holds more than `size` bytes.
    public static func inflate(_ src: [UInt8], size: Int) -> [UInt8]? {
        guard size >= 0 else { return nil }
        var out = [UInt8](repeating: 0, count: size)
        var n = 0
        let good: Bool = src.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                var b = Bits(p: s)
                while true {
                    let last = b.take(1), type = b.take(2)
                    if b.bad { return false }
                    switch type {
                    case 0:
                        // bytes as they are: what is left of the byte in hand is passed over, then a length and its opposite
                        b.hold = 0; b.held = 0
                        guard b.i + 4 <= s.count else { return false }
                        let len = Int(s[b.i]) | Int(s[b.i + 1]) << 8, not = Int(s[b.i + 2]) | Int(s[b.i + 3]) << 8
                        b.i += 4
                        guard len == ~not & 0xffff, b.i + len <= s.count, n + len <= size else { return false }
                        for k in 0..<len { o[n + k] = s[b.i + k] }
                        b.i += len; n += len
                    case 1, 2:
                        var lengths = fixed.0, distances = fixed.1
                        if type == 2 {
                            // the two code books come first, themselves packed with a third
                            let nlen = b.take(5) + 257, ndist = b.take(5) + 1, ncode = b.take(4) + 4
                            guard !b.bad, nlen <= 286, ndist <= 30 else { return false }
                            var l = [Int](repeating: 0, count: 19)
                            for k in 0..<ncode { l[order[k]] = b.take(3) }
                            guard !b.bad, let first = Book(l[...]), first.left == 0 else { return false }
                            var all = [Int](repeating: 0, count: nlen + ndist), k = 0
                            while k < nlen + ndist {
                                let sym = first.count.withUnsafeBufferPointer { c in first.symbol.withUnsafeBufferPointer { b.symbol(c, $0) } }
                                if b.bad { return false }
                                if sym < 16 { all[k] = sym; k += 1; continue }
                                var again = 0, what = 0
                                if sym == 16 { guard k > 0 else { return false }; what = all[k - 1]; again = 3 + b.take(2) }
                                else if sym == 17 { again = 3 + b.take(3) }
                                else { again = 11 + b.take(7) }
                                guard !b.bad, k + again <= nlen + ndist else { return false }
                                for _ in 0..<again { all[k] = what; k += 1 }
                            }
                            guard all[256] != 0 else { return false }       // there must be a way to say "the end"
                            guard let a = Book(all[0..<nlen]), a.left == 0 || nlen - a.count[0] == 1,
                                  let d = Book(all[nlen...]), d.left == 0 || ndist - d.count[0] == 1 else { return false }
                            lengths = a; distances = d
                        }
                        let ok: Bool = lengths.count.withUnsafeBufferPointer { lc in lengths.symbol.withUnsafeBufferPointer { ls in
                            distances.count.withUnsafeBufferPointer { dc in distances.symbol.withUnsafeBufferPointer { dsym in
                                while true {
                                    let sym = b.symbol(lc, ls)
                                    if b.bad { return false }
                                    if sym < 256 { guard n < size else { return false }; o[n] = UInt8(sym); n += 1; continue }
                                    if sym == 256 { return true }
                                    guard sym - 257 < 29 else { return false }
                                    let len = lengthBase[sym - 257] + b.take(lengthExtra[sym - 257])
                                    let far = b.symbol(dc, dsym)
                                    guard !b.bad, far < 30 else { return false }
                                    let dist = distanceBase[far] + b.take(distanceExtra[far])
                                    guard !b.bad, dist <= n, n + len <= size else { return false }
                                    // one byte at a time: the copy may run into what it is writing
                                    for k in 0..<len { o[n + k] = o[n + k - dist] }
                                    n += len
                                }
                            } }
                        } }
                        if !ok { return false }
                    default: return false
                    }
                    if last == 1 { return true }
                }
            }
        }
        guard good else { return nil }
        if n < size { out.removeLast(size - n) }
        return out
    }
}
