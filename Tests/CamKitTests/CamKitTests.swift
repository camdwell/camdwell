// XCTest comes with Xcode only. With the command-line tools alone these tests are left out so that the
// swift-testing suites (Tests/FakeCameraTests) can still build and run.
#if canImport(XCTest)
import XCTest
#if canImport(CoreMedia)
import CoreMedia
#endif
@testable import CamKit

final class CamKitTests: XCTestCase {
    /// The worked example in RFC 2617 section 3.5.
    func testDigestMatchesTheRFCExample() {
        var ch = AuthChallenge(["Digest realm=\"testrealm@host.com\", nonce=\"dcd98b7102dd2f0e8b11d0f600bfb0c093\", opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""], allowPlain: false)!
        let h = ch.header(method: "GET", uri: "/dir/index.html", Credentials(user: "Mufasa", password: "Circle Of Life"))
        // without qop the response is MD5(HA1:nonce:HA2)
        XCTAssertTrue(h.contains("response=\"670fd8c2df070c60b045671b8b24ff02\""), h)
        XCTAssertTrue(h.contains("opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""))
    }

    /// The standard check values for both hashes (RFC 1321 and FIPS 180), including messages longer than one block.
    func testHashesMatchTheirPublishedCheckValues() {
        XCTAssertEqual(hex(md5([])), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(hex(md5(Array("abc".utf8))), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(hex(md5(Array("12345678901234567890123456789012345678901234567890123456789012345678901234567890".utf8))), "57edf4a22be3c955ac49da2e2107b67a")
        XCTAssertEqual(hex(sha1([])), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        XCTAssertEqual(hex(sha1(Array("abc".utf8))), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(hex(sha1(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))), "84983e441c3bd26ebaae4aa1f95129e5e54670f1")
    }

    func testPlainLoginIsRefusedUnlessAllowed() {
        XCTAssertNil(AuthChallenge(["Basic realm=\"cam\""], allowPlain: false))
        XCTAssertNotNil(AuthChallenge(["Basic realm=\"cam\""], allowPlain: true))
        // offered both, the scrambled one is always taken
        let both = AuthChallenge(["Basic realm=\"cam\"", "Digest realm=\"cam\", nonce=\"abc\""], allowPlain: true)
        XCTAssertEqual(both?.digest, true)
    }

    func testAddressHelpers() {
        XCTAssertEqual(ipValue("192.168.1.20").map(ipString), "192.168.1.20")
        XCTAssertNil(ipValue("192.168.1"))
        XCTAssertNil(ipValue("192.168.1.256"))
        XCTAssertTrue(isPrivate(ipValue("10.1.2.3")!))
        XCTAssertTrue(isPrivate(ipValue("172.20.0.1")!))
        XCTAssertFalse(isPrivate(ipValue("172.32.0.1")!))
        XCTAssertFalse(isPrivate(ipValue("100.64.0.1")!))      // a VPN address is not the local network
    }

    func testStreamsArePickedForWallAndFullView() {
        func s(_ w: Int, _ h: Int, _ src: String = "a", codec: String = "H265") -> StreamInfo {
            StreamInfo(name: "\(w)", codec: codec, width: w, height: h, fps: 25, url: "rtsp://1.1.1.1/\(src)\(w)", source: src)
        }
        let ch = OnvifClient.group([s(2688, 1520), s(1280, 720), s(352, 288), s(2688, 1520, "b"), s(640, 360, "b")])
        XCTAssertEqual(ch.count, 2)
        XCTAssertEqual(ch[0].main.width, 2688)
        XCTAssertEqual(ch[0].sub.width, 1280)        // the thumbnail-sized stream is too small for a wall tile
        XCTAssertEqual(ch[1].sub.width, 640)
        let one = OnvifClient.group([s(1920, 1080)])
        XCTAssertEqual(one[0].sub, one[0].main)      // a camera with one stream uses it for both
        let tiny = OnvifClient.group([s(1920, 1080), s(352, 288)])
        XCTAssertEqual(tiny[0].sub.width, 352)       // when the only other stream is small, it is still used
    }

    func testHeaderValuesFindsEveryLine() {
        let t = "RTSP/1.0 401 Unauthorized\r\nCSeq: 1\r\nWWW-Authenticate: Digest realm=\"a\", nonce=\"b\"\r\nwww-authenticate: Basic realm=\"a\"\r\n"
        XCTAssertEqual(headerValues("WWW-Authenticate", t).count, 2)
    }

    func testSqueezedPicturesSayTheirTrueShape() {
        func shape(_ w: Int, _ h: Int) -> String { FMP4.pixelShape(width: w, height: h).map { "\($0.wide):\($0.high)" } ?? "square" }
        // a recorder's half-width pictures, and the analogue sizes
        XCTAssertEqual(shape(960, 1080), "2:1")
        XCTAssertEqual(shape(1280, 1440), "2:1")
        XCTAssertEqual(shape(960, 480), "8:9")
        XCTAssertEqual(shape(960, 576), "16:15")
        XCTAssertEqual(shape(704, 576), "12:11")
        XCTAssertEqual(shape(720, 480), "8:9")
        // ordinary pictures, and cameras turned on their side, are left as they are
        for (w, h) in [(1920, 1080), (2688, 1520), (1280, 720), (640, 480), (2560, 1920), (1080, 1920), (1520, 2688), (1536, 2048), (1944, 2592), (1080, 1080), (0, 0)] {
            XCTAssertEqual(shape(w, h), "square", "\(w)x\(h)")
        }
        // the size such a picture is shown at (the apps' snapshots are drawn at it)
        func shown(_ w: Int, _ h: Int) -> String { let s = FMP4.shownSize(width: w, height: h); return "\(s.width)x\(s.height)" }
        XCTAssertEqual(shown(960, 1080), "1920x1080")
        XCTAssertEqual(shown(960, 480), "960x540")
        XCTAssertEqual(shown(704, 576), "768x576")
        XCTAssertEqual(shown(1920, 1080), "1920x1080")
        XCTAssertEqual(shown(1080, 1920), "1080x1920")
        #if canImport(CoreMedia)
        // Apple's players are told through the picture format: 960x1080 is presented as 1920x1080, an ordinary picture as it is
        func presented(_ w: Int32, _ h: Int32) -> String {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: w, height: h, extensions: nil, formatDescriptionOut: &f)
            guard let f else { return "no format" }
            let s = CMVideoFormatDescriptionGetPresentationDimensions(FMP4.shaped(f), usePixelAspectRatio: true, useCleanAperture: false)
            return "\(Int(s.width))x\(Int(s.height))"
        }
        XCTAssertEqual(presented(960, 1080), "1920x1080")
        XCTAssertEqual(presented(1920, 1080), "1920x1080")
        XCTAssertEqual(presented(2688, 1520), "2688x1520")
        #endif
        // the stream's header carries it: the pixel's shape beside the codec's settings, the shown width in the track
        func header(_ w: Int, _ h: Int) -> [UInt8] {
            let sps = Data([0x67, 0x64, 0x00, 0x1f, 0xac]), pps = Data([0x68, 0xee, 0x3c, 0x80])
            return [UInt8](FMP4.initSegment(VideoTrack(codec: .h264, width: w, height: h, sets: [sps, pps], codecString: "avc1.64001f", ptl: [], chroma: 1, lumaDepth: 0, chromaDepth: 0)))
        }
        func find(_ name: String, _ b: [UInt8]) -> Int? { let n = Array(name.utf8); return (0...(b.count - 4)).first { Array(b[$0..<$0 + 4]) == n } }
        let squeezed = header(960, 1080), plain = header(1920, 1080)
        XCTAssertNil(find("pasp", plain))
        guard let p = find("pasp", squeezed), let k = find("tkhd", squeezed), let kp = find("tkhd", plain) else { return XCTFail("no pasp or tkhd box") }
        XCTAssertEqual(Array(squeezed[p + 4..<p + 12]), [0, 0, 0, 2, 0, 0, 0, 1])
        // tkhd: 4 name, 4 version and flags, 20 times and ids, 16 layer to reserved, 36 matrix, then width and height as 16.16
        XCTAssertEqual(Array(squeezed[k + 80..<k + 88]), [0x07, 0x80, 0, 0, 0x04, 0x38, 0, 0])
        XCTAssertEqual(Array(plain[kp + 80..<kp + 88]), [0x07, 0x80, 0, 0, 0x04, 0x38, 0, 0])
        // the sample entry still says the pixels that are really sent
        guard let e = find("avc1", Array(squeezed[(find("stsd", squeezed) ?? 0)...])) else { return XCTFail("no avc1 entry") }
        let at = (find("stsd", squeezed) ?? 0) + e
        XCTAssertEqual(Array(squeezed[at + 28..<at + 32]), [0x03, 0xc0, 0x04, 0x38])
    }
}
#endif
