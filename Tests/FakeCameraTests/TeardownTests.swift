import Foundation
import Testing
@testable import CamKit

/// A viewer that leaves says so: a camera with few places for viewers must not be left holding one for nobody.
@Test func leavingTellsTheCamera() {
    let lock = NSLock()
    var playing = false, said = ""
    let done = DispatchSemaphore(value: 0)
    let l = FakeListener { conn in
        guard answerUntilPlay(conn, sdp: minimalSDP) else { done.signal(); return }
        lock.lock(); playing = true; lock.unlock()
        if let (head, _) = conn.readMessage(timeout: 8) { lock.lock(); said = head; lock.unlock() }
        done.signal()
    }!
    let q = DispatchQueue(label: "teardown")
    let c = RTSPClient(url: URL(string: "rtsp://127.0.0.1:\(l.port)/x")!, credentials: nil, queue: q)
    c.start()
    for _ in 0..<100 { lock.lock(); let p = playing; lock.unlock(); if p { break }; usleep(50_000) }
    usleep(300_000)                       // the client has read the answer to PLAY
    q.sync { c.stop() }
    _ = done.wait(timeout: .now() + 10)
    l.stop()
    lock.lock(); let head = said; lock.unlock()
    #expect(head.hasPrefix("TEARDOWN "))
    #expect(head.contains("Session: 12345678"))
}
