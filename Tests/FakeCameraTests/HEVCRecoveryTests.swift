import Foundation
import Testing
@testable import CamKit

struct HEVCRecoveryTests {
    typealias Rig = VaultTests.Rig

    @Test("After source loss, HEVC resumes on an independent picture", arguments: [16, 92])
    func missingReferences(missing: Int) throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v, sound: AudioFormat(kind: .pcma, rate: 8000, channels: 1))
        let began = rig.time
        var expected = 0
        var lost = false
        for i in 0..<175 {
            let au = Rig.clip.frames[i % Rig.clip.frames.count]
            let key = Rig.isKey(au)
            if (27..<(27 + missing)).contains(i) {
                if !lost { v.hevcLoss("cam") }          // the reader saw a gap in the packet numbers
                lost = true
            } else {
                if key { lost = false }
                if !lost { expected += 1 }
                v.append("cam", au, key: key, rtp: rig.rtp)
                v.appendAudio("cam", Data(repeating: 0xd5, count: 320))
            }
            rig.advance(0.04); rig.rtp &+= 3600
        }
        v.close()
        let frames = VaultReaderTests.all(try #require(v.cursor("cam", at: began)))
        #expect(v.health().first?.hevcBreaks == 1)
        #expect(frames.count == expected)
        let after = try #require(frames.first { $0.t - began > 1.1 })
        #expect(after.key)
        #expect(after.t - began >= Double(27 + missing) / 25 - 0.05)
        for file in v.files("cam") {
            let paths = ["/usr/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
            guard let exe = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else { continue }
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = ["-nostdin", "-loglevel", "error", "-xerror", "-i", file.url.path, "-map", "0:v:0", "-map", "0:a:0", "-f", "null", "-"]
            p.standardError = pipe
            try p.run()
            let errors = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            #expect(errors.isEmpty, Comment(rawValue: String(errors.prefix(160))))
        }
    }
}

extension HEVCRecoveryTests {
    @Test("Empty packets are counted in the sequence and are not taken for lost video")
    func emptyPackets() throws {
        let cam = FakeCamera(genericProfile(codec: .h265))
        defer { cam.stop() }
        cam.rtsp.emptyPackets = true
        cam.rtsp.dropAfterFrames = 20
        let q = DispatchQueue(label: "test.hevc.empty")
        let client = RTSPClient(url: try #require(URL(string: cam.url("main"))), credentials: cam.creds(), queue: q)
        let ended = DispatchSemaphore(value: 0)
        var losses = 0, pictures = 0
        client.onHEVCLoss = { losses += 1 }
        client.onFrame = { _, _, _ in pictures += 1 }
        client.onClose = { _ in ended.signal() }
        client.start()
        #expect(ended.wait(timeout: .now() + 8) == .success)
        q.sync { client.stop() }
        #expect(losses == 0 && pictures >= 18, "\(losses) \(pictures)")
    }
    @Test("A camera that slows down and speeds up has lost nothing: every picture is kept")
    func changingRate() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        let began = rig.time
        var sent = 0
        for round in 0..<6 {
            let step = round % 2 == 0 ? 0.04 : 1.0
            for _ in 0..<(round % 2 == 0 ? 100 : 15) {
                let au = Rig.clip.frames[sent % Rig.clip.frames.count]
                v.append("cam", au, key: Rig.isKey(au), rtp: rig.rtp)
                sent += 1
                rig.advance(step); rig.rtp &+= UInt32(step * 90000)
            }
        }
        v.close()
        #expect(v.health().first?.hevcBreaks ?? 0 == 0)
        var frames = 0
        for f in v.files("cam") { frames += VaultReaderTests.all(try #require(VaultCursor(files: [f], at: f.start + 0.001))).count }
        #expect(frames == sent && rig.time > began)
    }
    @Test("A skipped packet sequence breaks the recording chain, but normal sequence wrap does not")
    func packetGap() throws {
        let rig = Rig(); defer { rig.clean() }
        let v = rig.vault()
        VaultTests.start(v)
        let cam = FakeCamera(genericProfile(codec: .h265))
        defer { cam.stop() }
        cam.rtsp.privateTrailer = true
        cam.rtsp.initialSequence = 65534
        cam.rtsp.omitVideoFrame = 4
        cam.rtsp.dropAfterFrames = 20
        let q = DispatchQueue(label: "test.hevc")
        let client = RTSPClient(url: try #require(URL(string: cam.url("main"))), credentials: cam.creds(), queue: q)
        let ended = DispatchSemaphore(value: 0)
        client.onHEVCLoss = { v.hevcLoss("cam"); rig.advance(0.1) }
        client.onFrame = { au, key, ts in
            v.append("cam", au, key: key, rtp: ts)
            rig.advance(0.1)
        }
        client.onClose = { _ in ended.signal() }
        let start = rig.time
        client.start()
        let done = ended.wait(timeout: .now() + 8)
        q.sync { client.stop() }
        v.close()
        #expect(done == .success)
        #expect(v.health().first?.hevcBreaks == 1)
        let frames = VaultReaderTests.all(try #require(v.cursor("cam", at: start)))
        try #require(frames.count == 14)
        #expect(frames[4].key)
        #expect(abs(frames[4].t - start - 1) < 0.01)
    }
}
