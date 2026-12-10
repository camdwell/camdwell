import Foundation
import Testing
@testable import CamKit

/// A stream that has to wait for a complete picture asks its recorder for one; one that does not, never asks.
@Test func aWaitingStreamAsksOnceItHasWaited() {
    // the first viewer of a stream is sent a complete picture first: nothing is asked, and the start was not slow
    var first = KeyWatch()
    #expect(first.arrived(key: true, waiting: true, now: 10.0) == false)
    for i in 1...300 { #expect(first.arrived(key: false, waiting: false, now: 10.0 + Double(i) * 0.04) == false) }
    #expect(first.arrived(key: true, waiting: false, now: 22.1) == false)
    #expect(abs(first.gap - 12.1) < 0.001)
    #expect(first.waited == 0)
    #expect(first.note == "full pictures 12 s apart")
    #expect(KeyWatch.note(gap: first.gap, waited: first.waited, sentence: true) == "This camera sends a full picture only every 12 s.")

    // a viewer who joins in the middle: asked after a second of nothing to show, and not again straight away
    var late = KeyWatch()
    var asks = [Double]()
    var t = 100.0
    while t < 109.5 { if late.arrived(key: false, waiting: true, now: t) { asks.append(t) }; t += 0.04 }
    #expect(asks.count == 3)                                   // after 1 s, then every 4 s, three times at most
    #expect(abs(asks[0] - 101.0) < 0.05 && abs(asks[1] - 105.0) < 0.05)
    t = 120.0
    while t < 124 { #expect(late.arrived(key: false, waiting: true, now: t) == false); t += 0.04 }   // no fourth ask
    #expect(late.arrived(key: true, waiting: true, now: 124.0) == false)
    #expect(late.waited > 20)
    #expect(late.arrived(key: true, waiting: false, now: 136.0) == false)
    #expect(late.note == "slow to start: full pictures 12 s apart")
    #expect(KeyWatch.note(gap: late.gap, waited: late.waited, sentence: true) == "Slow to start: this camera sends a full picture only every 12 s.")

    // the ask worked: the full picture came a moment later, so the start was not a slow one
    var helped = KeyWatch()
    #expect(helped.arrived(key: false, waiting: true, now: 0) == false)
    #expect(helped.arrived(key: false, waiting: true, now: 1.0) == true)
    #expect(helped.arrived(key: true, waiting: true, now: 1.3) == false)
    #expect(helped.arrived(key: true, waiting: false, now: 13.4) == false)
    #expect(helped.note == "full pictures 12 s apart")
    // a picture that breaks later is asked for again
    #expect(helped.arrived(key: false, waiting: true, now: 15.0) == false)
    #expect(helped.arrived(key: false, waiting: true, now: 16.1) == true)

    // an ordinary camera (a full picture every second or two) is never asked and gets no remark
    var plain = KeyWatch()
    var asked = false
    for i in 0..<500 { if plain.arrived(key: i % 25 == 24, waiting: i < 24, now: Double(i) * 0.04) { asked = true } }
    #expect(!asked)
    #expect(plain.note == "")

    // a new connection starts from nothing
    late.reset()
    #expect(late.gap == 0 && late.waited == 0 && late.note == "")
}

/// The request itself: sent to the recorder's own stream number with its login, and only a plain "yes" counts.
@Test func theRecorderIsAskedForACompletePictureWithItsLogin() {
    let lock = NSLock()
    var lines = [String](), bodies = 0, refuse = false
    let nonce = randomToken(16)
    let l = FakeListener { conn in
        guard let (head, body) = conn.readMessage(timeout: 5) else { return }
        let first = String(head.split(separator: "\r\n").first ?? "")
        let method = String(first.split(separator: " ").first ?? "")
        let verdict = checkAuthorization(headerValue("Authorization", head), method: method, user: "viewer", password: "s3cret pass",
                                         allowBasic: false, allowMD5: true, allowSHA256: true, nonces: [nonce])
        lock.lock(); let no = refuse; lock.unlock()
        func answer(_ status: String, _ extra: String = "", _ xml: String = "") {
            conn.write("HTTP/1.1 \(status)\r\n\(extra)Content-Type: application/xml\r\nContent-Length: \(xml.utf8.count)\r\nConnection: close\r\n\r\n\(xml)")
        }
        switch verdict {
        case .ok:
            lock.lock(); lines.append(first); if !body.isEmpty { bodies += 1 }; lock.unlock()
            if no { answer("403 Forbidden", "", "<ResponseStatus><statusCode>4</statusCode><subStatusCode>notSupport</subStatusCode></ResponseStatus>") }
            else { answer("200 OK", "", "<ResponseStatus><statusCode>1</statusCode><statusString>OK</statusString></ResponseStatus>") }
        default:
            answer("401 Unauthorized", "WWW-Authenticate: Digest qop=\"auth\", realm=\"DS-7216\", nonce=\"\(nonce)\"\r\n")
        }
        conn.close()
    }!
    defer { l.stop() }

    let key = RecorderKey(host: "127.0.0.1:\(l.port)", track: "1101", Credentials(user: "viewer", password: "s3cret pass"))!
    #expect(key.ask())
    #expect(key.ask())                                         // the login challenge is remembered
    lock.lock(); let got = lines, sent = bodies; lock.unlock()
    #expect(got == ["PUT /ISAPI/Streaming/channels/1101/requestKeyFrame HTTP/1.1", "PUT /ISAPI/Streaming/channels/1101/requestKeyFrame HTTP/1.1"])
    #expect(sent == 0)

    // the lighter stream has its own number; a wrong password or a recorder that says no is not a yes
    #expect(RecorderKey.path(1102) == "/ISAPI/Streaming/channels/1102/requestKeyFrame")
    #expect(RecorderKey(host: "127.0.0.1:\(l.port)", track: "1101", Credentials(user: "viewer", password: "wrong"))!.status() == 401)
    lock.lock(); refuse = true; lock.unlock()
    #expect(key.status() == 403)
    #expect(!key.ask())

    // a stream number that is not one, or an address that is not one, asks nobody; nor does a recorder that is not there
    #expect(RecorderKey(host: "127.0.0.1", track: "main", Credentials(user: "a", password: "b")) == nil)
    #expect(RecorderKey(host: "127.0.0.1", track: "7", Credentials(user: "a", password: "b")) == nil)
    #expect(RecorderKey(host: "not an address", track: "1101", Credentials(user: "a", password: "b")) == nil)
    l.stop()
    #expect(key.status() == 0)
}
