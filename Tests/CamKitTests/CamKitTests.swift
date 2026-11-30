// XCTest comes with Xcode only. With the command-line tools alone these tests are left out so that the
// swift-testing suites (Tests/FakeCameraTests) can still build and run.
#if canImport(XCTest)
import XCTest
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
}
#endif
