import Foundation
import Testing
@testable import CamKit

@Test func fallbackRequiresSecureBaseAndSingleCameraID() {
    let base = "https://example.invalid:8443"
    #expect(PlaybackFallback.validEndpoint(base, cameraID: "cam-1_a.2"))
    for bad in ["http://example.invalid", "https://u@example.invalid", base + "/another",
                base + "?x=1", base + "#fragment", "https://", ""] {
        #expect(!PlaybackFallback.validEndpoint(bad, cameraID: "1"))
    }
    for id in ["", ".", "..", "../a", "%2F", "a/b", "a?b", "a#b"] {
        #expect(!PlaybackFallback.validEndpoint(base, cameraID: id))
    }
}

@Test func onlyInitialConnectionFailureAllowsFallback() {
    for code in [0, 401, 404, 503] {
        let listener = FakeListener { conn in
            guard let (head, _) = conn.readMessage(timeout: 3) else { return }
            let seq = headerValue("CSeq", head) ?? "1"
            conn.write("RTSP/1.0 \(code) Test\r\nCSeq: \(seq)\r\nContent-Length: 0\r\n\r\n")
        }!
        if code == 0 { listener.stop() }
        defer { listener.stop() }
        let q = DispatchQueue(label: "fallback-test")
        let client = RTSPClient(url: URL(string: "rtsp://127.0.0.1:\(listener.port)/replay/")!, queue: q)
        let done = DispatchSemaphore(value: 0)
        client.onClose = { _ in done.signal() }
        client.start()
        let closed = done.wait(timeout: .now() + 10)
        #expect(closed == .success)
        q.sync {
            #expect(client.initialConnectionFailed == (code == 0))
            #expect(client.loginRefused == (code == 401))
            #expect(client.refusedViewer == (code == 503))
            client.stop()
        }
    }
}

