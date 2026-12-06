// XCTest comes with Xcode only. With the command-line tools alone these tests are left out so that the
// swift-testing suites (Tests/FakeCameraTests) can still build and run.
#if canImport(XCTest)
import XCTest
@testable import CamKit

final class DetectionTests: XCTestCase {
    func testAnAddressCannotCarryASecondRequestAndATokenCannotBecomeATag() {
        // a line break hidden in a detector's address is refused before anything is sent (the address is a port nobody listens on)
        for bad in ["http://127.0.0.1:9/x%0d%0aHost:%20other", "http://127.0.0.1:9/a%20b", "http://127.0.0.1:9/%00"] {
            guard case .failed(let why) = ObjectDetector.detect(address: bad, jpeg: Data([0xff, 0xd8]), timeout: 1) else { return XCTFail(bad) }
            XCTAssertEqual(why, "That is not an address.", bad)
        }
        // the same in a camera's address when it is asked to describe itself
        XCTAssertEqual(CameraLogin.describe("rtsp://127.0.0.1:9/live\r\nX: y", nil).status, 0)
        XCTAssertEqual(CameraLogin.describe("rtsp://127.0.0.1:9/li ve", nil).status, 0)
        // what a camera calls a preset stays text inside the request it is put into
        XCTAssertEqual(xmlText("1</PresetToken><Evil a=\"b\">&"), "1&lt;/PresetToken&gt;&lt;Evil a=\"b\"&gt;&amp;")
        XCTAssertEqual(xmlText("Profile_1"), "Profile_1")
    }

    private func frame(_ w: Int, _ h: Int, fill: UInt8 = 100, block: (Int, Int, Int, Int)? = nil, noise: Bool = false) -> [UInt8] {
        var f = [UInt8](repeating: fill, count: w * h)
        if noise { for i in 0..<f.count { f[i] = UInt8(clamping: Int(fill) + (i * 7919 % 5) - 2) } }
        if let (x0, y0, bw, bh) = block { for y in y0..<(y0 + bh) { for x in x0..<(x0 + bw) { f[y * w + x] = 230 } } }
        return f
    }
    private func feed(_ d: MotionDetector, _ f: [UInt8]) -> MotionDetector.Reading { f.withUnsafeBufferPointer { d.feed($0) } }

    func testG711() {
        // the loudest and quietest codes of each flavour, as every G.711 table gives them
        XCTAssertEqual([UInt8](G711.pcm(Data([0xff, 0x7f, 0x00, 0x80]), alaw: false)), [0x00, 0x00, 0x00, 0x00, 0x84, 0x82, 0x7c, 0x7d])
        XCTAssertEqual([UInt8](G711.pcm(Data([0xd5, 0x55]), alaw: true)), [0x08, 0x00, 0xf8, 0xff])
    }

    func testAACSettings() {
        XCTAssertEqual([UInt8](AudioFormat(kind: .aac, rate: 16000, channels: 1).aacConfig), [0x14, 0x08])
        XCTAssertEqual([UInt8](AudioFormat(kind: .aac, rate: 44100, channels: 2).aacConfig), [0x12, 0x10])
        let head = [UInt8](FMP4.audioInit(AudioFormat(kind: .aac, rate: 16000, channels: 1)))
        XCTAssertEqual(Array(head[4..<8]), Array("ftyp".utf8))
    }

    func testADTSHeaderIsTakenOffAAC() {
        // a 12-byte frame: 7 bytes of ADTS header announcing 12 bytes in all, then 5 bytes of sound
        let wrapped: [UInt8] = [0xff, 0xf1, 0x60, 0x40, 0x01, 0x9f, 0xfc, 1, 2, 3, 4, 5]
        XCTAssertEqual([UInt8](RTSPClient.bareAAC(wrapped[...])), [1, 2, 3, 4, 5])
        // the same first bytes with a length that does not fit are sound, not a header
        let plain: [UInt8] = [0xff, 0xf1, 0x60, 0x40, 0x07, 0x9f, 0xfc, 1, 2, 3, 4, 5]
        XCTAssertEqual([UInt8](RTSPClient.bareAAC(plain[...])), plain)
    }

    func testSpaceKeptFreeFitsTheDisk() {
        XCTAssertEqual(Recording.reserve(total: 1_000_000_000_000), 50_000_000_000)      // a large disk: a twentieth
        XCTAssertEqual(Recording.reserve(total: 64_000_000_000), 5_000_000_000)          // an ordinary one: 5 GB
        XCTAssertEqual(Recording.reserve(total: 2_000_000_000), 500_000_000)             // a small one: a quarter, not more than the disk holds
    }

    func testStillSceneIsQuiet() {
        let d = MotionDetector(width: 160, height: 90)
        for _ in 0..<40 { XCTAssertFalse(feed(d, frame(160, 90, noise: true)).moving) }
    }

    func testSomethingMovingIsNoticed() {
        let d = MotionDetector(width: 160, height: 90)
        for _ in 0..<20 { _ = feed(d, frame(160, 90)) }
        let r = feed(d, frame(160, 90, block: (64, 32, 24, 24)))
        XCTAssertTrue(r.moving)
        XCTAssertNotNil(r.box)
        if let b = r.box { XCTAssertEqual(b.0, 0.4, accuracy: 0.06); XCTAssertEqual(b.1, 0.33, accuracy: 0.08) }
    }

    func testWholePictureChangingIsNotMovement() {
        let d = MotionDetector(width: 160, height: 90)
        for _ in 0..<20 { _ = feed(d, frame(160, 90)) }
        XCTAssertFalse(feed(d, frame(160, 90, fill: 200)).moving)          // a light switched on
        for _ in 0..<6 { XCTAssertFalse(feed(d, frame(160, 90, fill: 200)).moving) }
    }

    func testAClockOnThePictureIsIgnored() {
        let d = MotionDetector(width: 160, height: 90, sensitivity: .high)
        var moved = 0
        for i in 0..<80 {
            // a patch in the corner that changes with every picture, the way a printed clock does
            let r = feed(d, frame(160, 90, block: i % 2 == 0 ? (0, 0, 40, 8) : nil))
            if i >= 40, r.moving { moved += 1 }
        }
        XCTAssertEqual(moved, 0)
    }

    func testEventsBeginAndEnd() {
        let t = EventTracker(camera: "c")
        let still = MotionDetector.Reading(changed: 0, moving: false, box: nil), moving = MotionDetector.Reading(changed: 0.05, moving: true, box: (0, 0, 1, 1))
        if case .none = t.feed(moving, at: 100) {} else { XCTFail("one picture alone must not begin an event") }
        guard case .began(let e) = t.feed(moving, at: 101) else { return XCTFail("two in a row begin one") }
        XCTAssertEqual(e.start, 101)
        if case .ended = t.feed(still, at: 104) { XCTFail("ended too soon") }
        guard case .ended(let done) = t.feed(still, at: 110) else { return XCTFail("a quiet spell ends it") }
        XCTAssertEqual(done.id, e.id); XCTAssertEqual(done.end, 101, accuracy: 1.01)
        XCTAssertNil(t.current)
    }

    func testEventListKeepsAndForgets() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("camdwell-test-" + randomHex(6))
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = EventLog(folder: dir)
        log.put(CamEvent(id: "a", camera: "c1", start: 10, end: 20, peak: 0.1))
        log.put(CamEvent(id: "b", camera: "c2", start: 30, end: 40, peak: 0.1))
        log.put(CamEvent(id: "a", camera: "c1", start: 10, end: 25, peak: 0.2, labels: ["person": 0.9]))
        XCTAssertEqual(log.list(from: 0, to: 100).count, 2)
        XCTAssertEqual(log.list(from: 0, to: 100, camera: "c1").first?.labels["person"], 0.9)
        XCTAssertEqual(log.list(from: 26, to: 100).map { $0.id }, ["b"])
        log.save()
        XCTAssertEqual(EventLog(folder: dir).list(from: 0, to: 100).count, 2)
        log.drop(before: 26)
        XCTAssertEqual(log.list(from: 0, to: 100).map { $0.id }, ["b"])
    }
}

final class RecorderPlaybackTests: XCTestCase {
    func testHikvisionUsesTheRecordersClockTime() {
        var c = DateComponents(); c.year = 2026; c.month = 11; c.day = 29; c.hour = 20; c.minute = 10; c.second = 11
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let t = utc.date(from: c)!
        // 20:10:11 UTC is 22:10:11 in Johannesburg: that clock time is what the recorder must be given
        let p = RecorderPlayback.path(vendor: "hik", track: "801", from: t, span: 300, zone: TimeZone(identifier: "Africa/Johannesburg")!)
        XCTAssertEqual(p, "/Streaming/tracks/801?starttime=20261129T221011Z&endtime=20261129T221511Z")
    }
    func testUniviewUsesEpochSeconds() {
        let t = Date(timeIntervalSince1970: 1_795_983_011)
        XCTAssertEqual(RecorderPlayback.path(vendor: "uniview", track: "15", from: t, span: 600), "/c15/b1795983011/e1795983611/replay/")
        XCTAssertEqual(RecorderPlayback.url(host: "10.0.0.5", vendor: "uniview", track: "2", from: t, span: 60)?.absoluteString, "rtsp://10.0.0.5:554/c2/b1795983011/e1795983071/replay/")
    }
}
#endif
