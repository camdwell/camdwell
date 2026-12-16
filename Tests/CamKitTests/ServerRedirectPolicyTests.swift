import Foundation
import Testing
@testable import CamKit

struct ServerRedirectPolicyTests {
    @Test func sameOriginRedirectIsAllowed() {
        #expect(ServerRedirectPolicy.allows(from: URL(string: "https://cam.example/play/a"), to: URL(string: "https://CAM.EXAMPLE:443/play/b")))
    }

    @Test func sameHostMayMoveFromPlainToSecureOnTheUsualPorts() {
        #expect(ServerRedirectPolicy.allows(from: URL(string: "http://cam.example/live"), to: URL(string: "https://cam.example/live")))
        #expect(ServerRedirectPolicy.allows(from: URL(string: "http://cam.example:80/live"), to: URL(string: "https://cam.example:443/live")))
    }

    @Test(arguments: [
        ("https://cam.example/live", "https://other.example/live"),
        ("http://cam.example/live", "https://other.example/live"),
        ("http://cam.example:8719/live", "https://cam.example/live"),
        ("http://cam.example/live", "https://cam.example:8443/live"),
        ("http://cam.example/live", "https://user:secret@cam.example/live"),
        ("https://cam.example/live", "ftp://cam.example/live"),
        ("https://cam.example/live", "http://cam.example/live"),
        ("http://cam.example/live", "http://cam.example:8080/live"),
        ("https://cam.example/live", "https://user:secret@cam.example/live"),
        ("https://cam.example/live", "file:///etc/passwd"),
    ])
    func unsafeRedirectIsRejected(pair: (String, String)) {
        #expect(!ServerRedirectPolicy.allows(from: URL(string: pair.0), to: URL(string: pair.1)))
    }
}
