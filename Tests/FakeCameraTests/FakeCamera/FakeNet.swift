import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// Loopback-only TCP plumbing for the fake camera. Every listener binds 127.0.0.1 on an ephemeral port and lives
// only as long as the test that made it. Nothing here ever connects out.

#if canImport(Darwin)
let kSockStream = SOCK_STREAM
private let kNoSignal: Int32 = 0
#else
let kSockStream = Int32(SOCK_STREAM.rawValue)
private let kNoSignal = Int32(MSG_NOSIGNAL)
#endif

/// One accepted connection. Writes are serialised so that RTP and RTSP replies never interleave mid-message.
final class FakeConn {
    let fd: Int32
    private let wlock = NSLock()
    private var closed = false
    private var pending = Data()

    init(fd: Int32) {
        self.fd = fd
        #if canImport(Darwin)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    /// Reads whatever arrives within `timeout`. nil when the peer has gone or nothing came.
    func read(timeout: Double) -> Data? {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 16384)
        let n = recv(fd, &buf, buf.count, 0)
        return n > 0 ? Data(buf[0..<n]) : nil
    }

    /// Reads one HTTP- or RTSP-style message: the header block and, when Content-Length says so, its body.
    /// Interleaved "$" frames a client may send (RTCP) are skipped.
    func readMessage(timeout: Double) -> (head: String, body: Data)? {
        let end = Date().timeIntervalSince1970 + timeout
        let sep = Data("\r\n\r\n".utf8)
        while true {
            while pending.count >= 4, pending[pending.startIndex] == 0x24 {
                let s = pending.startIndex
                let len = Int(pending[s + 2]) << 8 | Int(pending[s + 3])
                guard pending.count >= 4 + len else { break }
                pending.removeFirst(4 + len)
            }
            if let r = pending.range(of: sep) {
                let head = String(decoding: pending[pending.startIndex..<r.lowerBound], as: UTF8.self)
                let len = headerValue("Content-Length", head).flatMap { Int($0) } ?? 0
                let total = pending.distance(from: pending.startIndex, to: r.upperBound) + max(0, len)
                if pending.count >= total {
                    let body = Data(pending[r.upperBound..<(pending.startIndex + total)])
                    pending.removeFirst(total)
                    return (head, body)
                }
            }
            let left = end - Date().timeIntervalSince1970
            guard left > 0, pending.count < 2_000_000, let more = read(timeout: left) else { return nil }
            pending.append(more)
        }
    }

    @discardableResult func write(_ d: Data) -> Bool {
        wlock.lock(); defer { wlock.unlock() }
        guard !closed else { return false }
        return d.withUnsafeBytes { raw -> Bool in
            var sent = 0
            while sent < raw.count {
                let n = send(fd, raw.baseAddress! + sent, raw.count - sent, kNoSignal)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    @discardableResult func write(_ s: String) -> Bool { write(Data(s.utf8)) }

    func close() {
        wlock.lock(); defer { wlock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(fd, Int32(2))
    }

    // A descriptor's number is handed out again at once (to another test's camera or to CamKit's own connection, in
    // this same process), so closing it here, while another thread may be about to read from it, would let that
    // thread read, or end, some other connection. So the connection is only shut here (which wakes any reader) and
    // its number is given back when nothing can be using it any more. (On a Mac this once closed at once, and the
    // tests run in parallel failed now and then with "the camera closed the connection".)
    deinit {
        #if canImport(Darwin)
        Darwin.close(fd)
        #else
        Glibc.close(fd)
        #endif
    }
}

/// A listening socket on 127.0.0.1 with a thread per connection. `stop()` closes the listener and every connection.
final class FakeListener {
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var conns = [FakeConn]()
    private var stopped = false
    /// Connections accepted so far.
    private(set) var accepted = 0
    /// Shared with the accepting thread, which outlives this object: it alone closes the listener, then says so.
    private final class Gate { let lock = NSLock(); var stopped = false; let closed = DispatchSemaphore(value: 0) }
    private let gate = Gate()

    init?(_ handler: @escaping (FakeConn) -> Void) {
        let s = socket(AF_INET, kSockStream, 0)
        guard s >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in()
        #if canImport(Darwin)
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = 0
        a.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)          // loopback only, never the LAN
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard r == 0, listen(s, 64) == 0 else { _ = shutdown(s, 2); return nil }
        var bound = sockaddr_in()
        var bl = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &bl) } }
        fd = s
        port = UInt16(bigEndian: bound.sin_port)
        let gate = self.gate
        Thread.detachNewThread { [weak self] in
            while true {
                var src = sockaddr_in()
                var sl = socklen_t(MemoryLayout<sockaddr_in>.size)
                let c = withUnsafeMutablePointer(to: &src) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(s, $0, &sl) } }
                #if canImport(Darwin)
                // A Mac's shutdown does not wake accept, so stop() wakes it with a connection of its own; the listener's
                // number is given back here, by the only thread that uses it, as on Linux.
                gate.lock.lock(); let over = gate.stopped; gate.lock.unlock()
                if over { if c >= 0 { Darwin.close(c) }; Darwin.close(s); gate.closed.signal(); return }
                guard c >= 0 else { usleep(1000); continue }
                guard let me = self else { _ = shutdown(c, 2); Darwin.close(c); continue }
                #else
                // the listener's number is given back here, by the only thread that uses it (see FakeConn)
                guard c >= 0 else { Glibc.close(s); return }
                guard let me = self else { _ = shutdown(c, 2); Glibc.close(c); Glibc.close(s); return }
                #endif
                let conn = FakeConn(fd: c)
                me.lock.lock()
                if me.stopped {
                    me.lock.unlock(); conn.close()
                    #if canImport(Darwin)
                    Darwin.close(s); gate.closed.signal()
                    #else
                    Glibc.close(s)
                    #endif
                    return
                }
                me.conns.append(conn); me.accepted += 1
                me.lock.unlock()
                Thread.detachNewThread { handler(conn); conn.close() }
            }
        }
    }

    func stop() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        gate.lock.lock(); gate.stopped = true; gate.lock.unlock()
        stopped = true
        let all = conns; conns = []
        lock.unlock()
        shutdown(fd, Int32(2))              // on Linux this wakes the accepting thread, which then closes it
        #if canImport(Darwin)
        // wake the accepting thread with a connection of our own, and wait until it has let the port go, so that a
        // port stopped here is refused straight after, as before
        let w = socket(AF_INET, kSockStream, 0)
        if w >= 0 {
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = port.bigEndian
            a.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
            _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(w, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            _ = gate.closed.wait(timeout: .now() + 2)
            Darwin.close(w)
        }
        #endif
        all.forEach { $0.close() }
    }

    deinit { stop() }
}

/// A port on 127.0.0.1 that nothing listens on (bound, never listened, then released), for "no ONVIF here".
func deadLoopbackPort() -> UInt16 {
    let l = FakeListener { _ in }
    let p = l?.port ?? 1
    l?.stop()
    return p
}

// MARK: text helpers shared by both servers

func headerValue(_ name: String, _ head: String) -> String? {
    for line in head.components(separatedBy: "\r\n") {
        guard let i = line.firstIndex(of: ":"), line[..<i].lowercased() == name.lowercased() else { continue }
        return line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
    }
    return nil
}

func firstGroup(_ pattern: String, _ text: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
          let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), m.numberOfRanges > 1,
          let r = Range(m.range(at: 1), in: text) else { return nil }
    return String(text[r])
}

/// One `key=value` or `key="value"` field of a Digest header.
func digestField(_ key: String, _ header: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: "(?:^|[\\s,])" + key + "\\s*=\\s*(?:\"([^\"]*)\"|([^,\\s]+))", options: .caseInsensitive),
          let m = re.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)) else { return nil }
    for i in 1...2 { if let r = Range(m.range(at: i), in: header) { return String(header[r]) } }
    return nil
}

func hexString<D: Sequence>(_ d: D) -> String where D.Element == UInt8 { d.map { String(format: "%02x", $0) }.joined() }
func md5Hex(_ s: String) -> String { hexString(Insecure.MD5.hash(data: Data(s.utf8))) }
func sha256Hex(_ s: String) -> String { hexString(SHA256.hash(data: Data(s.utf8))) }
func randomToken(_ bytes: Int = 16) -> String { hexString((0..<bytes).map { _ in UInt8.random(in: 0...255) }) }

/// What a login check on one request came to.
enum AuthVerdict { case none, ok, wrong }

/// Checks an HTTP/RTSP `Authorization` header the way a camera does. Uses CryptoKit, not CamKit's own hashes,
/// so the two implementations check each other.
func checkAuthorization(_ header: String?, method: String, user: String, password: String,
                        allowBasic: Bool, allowMD5: Bool, allowSHA256: Bool, nonces: Set<String>) -> AuthVerdict {
    guard let h = header, !h.isEmpty else { return .none }
    if h.lowercased().hasPrefix("basic ") {
        guard allowBasic, let d = Data(base64Encoded: String(h.dropFirst(6)).trimmingCharacters(in: .whitespaces)) else { return .wrong }
        return String(decoding: d, as: UTF8.self) == "\(user):\(password)" ? .ok : .wrong
    }
    guard h.lowercased().hasPrefix("digest ") else { return .wrong }
    let algo = (digestField("algorithm", h) ?? "MD5").uppercased()
    guard (algo.hasPrefix("MD5") && allowMD5) || (algo.hasPrefix("SHA-256") && allowSHA256), ["MD5", "MD5-SESS", "SHA-256", "SHA-256-SESS"].contains(algo) else { return .wrong }
    let H: (String) -> String = algo.hasPrefix("SHA-256") ? sha256Hex : md5Hex
    guard let u = digestField("username", h), let realm = digestField("realm", h), let nonce = digestField("nonce", h),
          let uri = digestField("uri", h), let resp = digestField("response", h), u == user, nonces.contains(nonce) else { return .wrong }
    var ha1 = H("\(user):\(realm):\(password)")
    // the "-sess" variants hash the nonce and the client's own nonce into the first hash (RFC 7616 section 3.4.2)
    if algo.hasSuffix("-SESS") {
        guard let cn = digestField("cnonce", h) else { return .wrong }
        ha1 = H("\(ha1):\(nonce):\(cn)")
    }
    let ha2 = H("\(method):\(uri)")
    let want: String
    if let qop = digestField("qop", h) {
        guard let nc = digestField("nc", h), let cn = digestField("cnonce", h) else { return .wrong }
        want = H("\(ha1):\(nonce):\(nc):\(cn):\(qop):\(ha2)")
    } else {
        want = H("\(ha1):\(nonce):\(ha2)")
    }
    return want == resp.lowercased() ? .ok : .wrong
}
