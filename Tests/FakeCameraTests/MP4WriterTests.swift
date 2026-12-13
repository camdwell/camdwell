import Foundation
import Testing
@testable import CamKit

/// Recording files: real pictures and sound are written the way the recorder will write them, and the result is
/// checked twice: by walking the file's own structure, and, where FFmpeg's `ffprobe` is installed, by asking that
/// ordinary tool what it makes of the file.
@Suite("Recording files (MP4)")
struct MP4WriterTests {
    static func boxes(_ d: Data) -> [(String, Int)] {
        var out = [(String, Int)](), i = 0
        let b = [UInt8](d)
        while i + 8 <= b.count {
            let n = Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
            out.append((String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self), n))
            guard n >= 8, i + n <= b.count else { return out + [("BROKEN", 0)] }
            i += n
        }
        return out
    }

    static let ffprobe: String? = ["/usr/bin/ffprobe", "/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe"].first { FileManager.default.isExecutableFile(atPath: $0) }

    /// What ffprobe says about a file: one line per stream ("video,hevc,640,360" / "audio,aac,16000,1"), the number
    /// of packets it could read from each, and how long it thinks the file is.
    static func probe(_ u: URL) -> (streams: [String], packets: [Int], seconds: Double, errors: String)? {
        guard let tool = ffprobe else { return nil }
        func run(_ args: [String]) -> (String, String) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
            let o = Pipe(), e = Pipe(); p.standardOutput = o; p.standardError = e
            try? p.run()
            let out = o.fileHandleForReading.readDataToEndOfFile(), err = e.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self))
        }
        let (s, err) = run(["-v", "error", "-count_packets", "-show_entries", "stream=codec_type,codec_name,width,height,sample_rate,channels,nb_read_packets:format=duration", "-of", "json", u.path])
        guard let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any], let list = j["streams"] as? [[String: Any]] else { return ([], [], 0, err) }
        var lines = [String](), counts = [Int]()
        for st in list {
            let type = st["codec_type"] as? String ?? "?", name = st["codec_name"] as? String ?? "?"
            if type == "video" { lines.append("video,\(name),\(st["width"] as? Int ?? 0),\(st["height"] as? Int ?? 0)") }
            else { lines.append("audio,\(name),\(st["sample_rate"] as? String ?? "?"),\(st["channels"] as? Int ?? 0)") }
            counts.append(Int(st["nb_read_packets"] as? String ?? "") ?? -1)
        }
        let dur = Double((j["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
        return (lines, counts, dur, err)
    }

    /// Writes `seconds` of a clip at 25 pictures a second, a piece per complete picture, with sound if asked for.
    static func write(_ codec: FakeCodec, sound: AudioFormat?, seconds: Int = 4) throws -> (URL, pictures: Int, soundUnits: Int) {
        let clip = FakeClip.load(codec, .main)
        let track = try #require(FMP4.track(codec == .h264 ? .h264 : .h265, clip.sets))
        var file = FMP4.recordingHeader(track, sound: sound)
        func isKey(_ au: [Data]) -> Bool {
            au.contains { n in codec == .h264 ? n[n.startIndex] & 0x1f == 5 : (16...23).contains((n[n.startIndex] >> 1) & 0x3f) }
        }
        var group = [FMP4.Picture](), written = 0, seq: UInt32 = 1, vTime: UInt64 = 0, sTime: UInt64 = 0, units = 0
        let aac = FakeAAC.shared.frames
        var nextAAC = 0
        func flush() {
            guard !group.isEmpty else { return }
            let span = Double(group.count) / 25
            var packets = [Data]()
            var samples: UInt64 = 0
            if let s = sound {
                if s.kind == .aac {
                    let n = Int((span * Double(s.rate) / 1024).rounded())
                    for _ in 0..<n { packets.append(aac[nextAAC % aac.count].bare); nextAAC += 1 }
                    samples = UInt64(n) * 1024; units += n
                } else {
                    let n = Int(span * Double(s.rate))
                    packets = stride(from: 0, to: n, by: 160).map { Data(repeating: 0xd5, count: min(160, n - $0)) }
                    samples = UInt64(n); units += n
                }
            }
            file.append(FMP4.recordingFragment(sequence: seq, videoTime: vTime, pictures: group, sound: sound, soundTime: sTime, packets: packets))
            seq += 1; vTime += UInt64(group.count) * 3600; sTime += samples; written += group.count; group = []
        }
        var i = 0
        while written + group.count < seconds * 25 {
            let au = clip.frames[i % clip.frames.count]; i += 1
            let key = isKey(au)
            if group.isEmpty && written == 0 && !key { continue }                // a file starts on a complete picture
            if key { flush() }
            group.append(FMP4.Picture(nals: au, key: key, duration: 3600))
        }
        flush()
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("camdwell-mp4test-\(UUID().uuidString).mp4")
        try file.write(to: u)
        return (u, written, units)
    }

    @Test("a file of each kind is well formed, and an ordinary tool reads every picture and all the sound",
          arguments: [("h264", "none"), ("h264", "aac"), ("h264", "pcmu"), ("h265", "none"), ("h265", "aac"), ("h265", "pcma")])
    func wellFormed(_ codec: String, _ soundName: String) throws {
        let c: FakeCodec = codec == "h264" ? .h264 : .h265
        let sound: AudioFormat? = soundName == "aac" ? AudioFormat(kind: .aac, rate: 16000, channels: 1)
            : soundName == "pcmu" ? AudioFormat(kind: .pcmu, rate: 8000, channels: 1)
            : soundName == "pcma" ? AudioFormat(kind: .pcma, rate: 8000, channels: 1) : nil
        let (u, pictures, units) = try Self.write(c, sound: sound)
        // CAMDWELL_KEEP_MP4=<folder> keeps a copy of each file, to try in other players by hand
        if let keep = ProcessInfo.processInfo.environment["CAMDWELL_KEEP_MP4"] {
            try? FileManager.default.copyItem(at: u, to: URL(fileURLWithPath: keep).appendingPathComponent("\(codec)-\(soundName).mp4"))
        }
        defer { try? FileManager.default.removeItem(at: u) }
        let d = try Data(contentsOf: u)
        let b = Self.boxes(d)
        #expect(b.first?.0 == "ftyp" && b.dropFirst().first?.0 == "moov")
        #expect(!b.contains { $0.0 == "BROKEN" })
        let rest = b.dropFirst(2).map { $0.0 }
        #expect(!rest.isEmpty && rest.count % 2 == 0)
        #expect(stride(from: 0, to: rest.count, by: 2).allSatisfy { rest[$0] == "moof" && rest[$0 + 1] == "mdat" })
        #expect(b.reduce(0) { $0 + $1.1 } == d.count)
        let saved = u.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: saved) }
        try Data("old".utf8).write(to: saved)
        try VaultCursor.saveExport(u, mime: "video/mp4", to: saved)
        #expect(try Data(contentsOf: saved) == d)
        guard let p = Self.probe(saved) else { return }                              // no ffprobe on this machine
        #expect(p.errors == "", "ffprobe complained: \(p.errors)")
        #expect(p.streams.first == "video,\(c == .h264 ? "h264" : "hevc"),640,360")
        #expect(p.packets.first == pictures)
        #expect(abs(p.seconds - Double(pictures) / 25) < 0.2)
        if let s = sound {
            let name = s.kind == .aac ? "aac" : s.kind == .pcmu ? "pcm_mulaw" : "pcm_alaw"
            #expect(p.streams.count == 2 && p.streams.last == "audio,\(name),\(s.rate),1")
            // every frame of AAC is a packet; G.711 is handed over in whatever lumps the tool likes, so only that there is some
            if s.kind == .aac { #expect(p.packets.last == units) } else { #expect((p.packets.last ?? 0) > 0) }
        } else {
            #expect(p.streams.count == 1)
        }
    }

    @Test("a failed final move leaves an existing clip untouched")
    func failedMove() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = Data("original".utf8), dest = folder.appendingPathComponent("saved.mp4")
        try old.write(to: dest)
        #expect(throws: Error.self) { try VaultCursor.installExport(folder.appendingPathComponent("missing"), to: dest) }
        #expect(try Data(contentsOf: dest) == old)
    }

    @Test("login pages, missing types and truncated exports never replace an existing clip")
    func invalidExport() throws {
        let (file, _, _) = try Self.write(.h264, sound: nil)
        let dest = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: dest) }
        let video = try Data(contentsOf: file), old = Data("original".utf8), html = Data("<html>Sign in</html>".utf8)
        try old.write(to: dest)
        let headerSize = Self.boxes(video).prefix(2).reduce(0) { $0 + $1.1 }
        let cases: [(String?, Data)] = [("text/html", html), ("video/mp4", html), (nil, video), ("text/html", video),
            ("video/mp4", Data()), ("video/mp4", video.prefix(headerSize)), ("video/mp4", video.dropLast()),
            ("video/mp4", video + html)]
        for (mime, bytes) in cases {
            try bytes.write(to: file)
            #expect(throws: Error.self) { try VaultCursor.saveExport(file, mime: mime, to: dest) }
            #expect(try Data(contentsOf: dest) == old)
        }
    }

    @Test("a file cut off in the middle of a piece still plays up to the last whole piece")
    func cutShort() throws {
        let (u, pictures, _) = try Self.write(.h265, sound: AudioFormat(kind: .aac, rate: 16000, channels: 1), seconds: 6)
        defer { try? FileManager.default.removeItem(at: u) }
        let d = try Data(contentsOf: u)
        let b = Self.boxes(d)
        let lastPiece = b.suffix(2).reduce(0) { $0 + $1.1 }
        try d.prefix(d.count - lastPiece / 2).write(to: u)                      // the power went half-way through the last piece
        guard let p = Self.probe(u) else { return }
        #expect((p.packets.first ?? 0) > 0 && (p.packets.first ?? 0) < pictures)
        #expect(p.streams.count == 2)
    }
}
