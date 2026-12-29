import Foundation
#if canImport(Darwin)
import Darwin
private let kStream = SOCK_STREAM, kDgram = SOCK_DGRAM
private let kSendFlags: Int32 = 0
#elseif canImport(Glibc)
import Glibc
private let kStream = Int32(SOCK_STREAM.rawValue), kDgram = Int32(SOCK_DGRAM.rawValue)
private let kSendFlags = Int32(MSG_NOSIGNAL)
#elseif canImport(Musl)
import Musl
private let kStream = Int32(SOCK_STREAM), kDgram = Int32(SOCK_DGRAM)
private let kSendFlags = Int32(MSG_NOSIGNAL)
#endif
private let kIPProto = Int32(0)          // IPPROTO_IP

/// A broken connection must end in an error, not kill the whole program (macOS needs this set per socket; Linux per send).
func quietPipe(_ fd: Int32) {
    #if canImport(Darwin)
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    #endif
}

/// Sends all of `data`. False when the connection is gone.
func tcpSend(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw -> Bool in
        var sent = 0
        while sent < raw.count {
            let n = send(fd, raw.baseAddress! + sent, raw.count - sent, kSendFlags)
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

// Small POSIX socket helpers. Addresses are IPv4 in host byte order unless a name says otherwise.

public struct LocalNet: Equatable {
    public let name: String        // en0, en7 ...
    public let address: UInt32
    public let mask: UInt32
    public var network: UInt32 { address & mask }
    public var prefix: Int { mask.nonzeroBitCount }
}

public func ipString(_ a: UInt32) -> String { "\(a >> 24).\((a >> 16) & 255).\((a >> 8) & 255).\(a & 255)" }

public func ipValue(_ s: String) -> UInt32? {
    let p = s.split(separator: ".").compactMap { UInt32($0) }
    guard p.count == 4, p.allSatisfy({ $0 < 256 }) else { return nil }
    return p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]
}

func isPrivate(_ a: UInt32) -> Bool {
    a >> 24 == 10 || a >> 20 == (172 << 4 | 1) || a >> 16 == (192 << 8 | 168)
}

/// The wired and wireless networks this Mac is on. VPN tunnels, loopback and public addresses are left out:
/// cameras are looked for on the local network only.
public func localNetworks() -> [LocalNet] {
    var out = [LocalNet]()
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { return [] }
    defer { freeifaddrs(head) }
    var p = head
    while let i = p {
        defer { p = i.pointee.ifa_next }
        let flags = Int32(i.pointee.ifa_flags)
        // up, not loopback, not point-to-point (the same flag values on macOS and Linux)
        guard flags & 0x1 != 0, flags & 0x8 == 0, flags & 0x10 == 0,
              let sa = i.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET), let nm = i.pointee.ifa_netmask else { continue }
        let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        guard isPrivate(addr), mask != 0 else { continue }
        out.append(LocalNet(name: String(cString: i.pointee.ifa_name), address: addr, mask: mask))
    }
    return out
}

func sockaddrIn(_ ip: UInt32, _ port: UInt16) -> sockaddr_in {
    var a = sockaddr_in()
    #if canImport(Darwin)
    a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    #endif
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = port.bigEndian
    a.sin_addr = in_addr(s_addr: ip.bigEndian)
    return a
}

private func now() -> Double { Date().timeIntervalSince1970 }

/// Sends one datagram to a multicast group out of the interface with address `from`, and collects every answer for `wait` seconds.
func multicastQuery(from: UInt32, group: UInt32, port: UInt16, payload: Data, wait: Double) -> [(ip: UInt32, data: Data)] {
    let fd = socket(AF_INET, kDgram, 0)
    guard fd >= 0 else { return [] }
    defer { close(fd) }
    var ifa = in_addr(s_addr: from.bigEndian)
    setsockopt(fd, kIPProto, IP_MULTICAST_IF, &ifa, socklen_t(MemoryLayout<in_addr>.size))
    var ttl: UInt8 = 2
    setsockopt(fd, kIPProto, IP_MULTICAST_TTL, &ttl, 1)
    var local = sockaddrIn(from, 0)
    _ = withUnsafePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    var dst = sockaddrIn(group, port)
    for _ in 0..<2 {            // datagrams get lost; ask twice
        payload.withUnsafeBytes { raw in
            _ = withUnsafePointer(to: &dst) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, raw.baseAddress, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        usleep(120_000)
    }
    var out = [(UInt32, Data)]()
    let end = now() + wait
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let left = end - now()
        if left <= 0 { break }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        if poll(&pfd, 1, Int32(left * 1000)) <= 0 { break }
        var src = sockaddr_in()
        var sl = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &src) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &sl) } }
        if n > 0 { out.append((UInt32(bigEndian: src.sin_addr.s_addr), Data(buf[0..<n]))) }
    }
    return out
}

/// Which of `ports` accept a connection on each of `hosts`. Connections are opened a couple of hundred at a time
/// and nothing is sent: an accepted connection is closed straight away.
func sweep(hosts: [UInt32], ports: [UInt16], timeout: Double, progress: ((Int, Int) -> Void)? = nil) -> [UInt32: [UInt16]] {
    var targets = [(UInt32, UInt16)]()
    for p in ports { for h in hosts { targets.append((h, p)) } }      // by port, so one host never gets all its probes at once
    var open = [UInt32: [UInt16]]()
    let chunk = 180
    var done = 0
    while done < targets.count {
        let part = Array(targets[done..<min(done + chunk, targets.count)])
        var fds = [pollfd]()
        for (h, p) in part {
            let fd = socket(AF_INET, kStream, 0)
            if fd < 0 { fds.append(pollfd(fd: -1, events: 0, revents: 0)); continue }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
            var a = sockaddrIn(h, p)
            _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            fds.append(pollfd(fd: fd, events: Int16(POLLOUT), revents: 0))
        }
        let end = now() + timeout
        var pending = fds.filter { $0.fd >= 0 }.count
        while pending > 0 {
            let left = end - now()
            if left <= 0 { break }
            if poll(&fds, nfds_t(fds.count), Int32(left * 1000)) <= 0 { break }
            for i in fds.indices where fds[i].fd >= 0 && fds[i].revents != 0 {
                var err: Int32 = 0
                var el = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fds[i].fd, SOL_SOCKET, SO_ERROR, &err, &el)
                if err == 0, fds[i].revents & Int16(POLLOUT) != 0 { open[part[i].0, default: []].append(part[i].1) }
                close(fds[i].fd)
                fds[i].fd = -1
                pending -= 1
            }
        }
        for f in fds where f.fd >= 0 { close(f.fd) }
        done += part.count
        progress?(done, targets.count)
    }
    return open
}

/// Whether an HTTP answer read so far is whole by its own account: as many body bytes as `Content-Length` says, or a chunked
/// body up to its last chunk. An answer that says neither is whole only when the far end closes the connection.
func httpAnswerComplete(_ d: Data) -> Bool {
    guard d.starts(with: Data("HTTP/".utf8)), let sep = d.range(of: Data("\r\n\r\n".utf8)) else { return false }
    let head = String(decoding: d[d.startIndex..<sep.lowerBound], as: UTF8.self)
    if headerValues("Transfer-Encoding", head).contains(where: { $0.lowercased().contains("chunked") }) {
        return unchunk(d[sep.upperBound...]).complete
    }
    if let v = headerValues("Content-Length", head).first, let n = Int(v), n >= 0 { return d.endIndex - sep.upperBound >= n }
    return false
}

/// The body of a chunked HTTP answer with the chunk sizes taken out. `complete` is false when the last chunk (size 0) and
/// the blank line after it have not arrived; the text decoded so far is returned all the same.
func unchunk(_ body: Data) -> (data: Data, complete: Bool) {
    var out = Data()
    var i = body.startIndex
    let crlf = Data("\r\n".utf8)
    while true {
        guard let eol = body.range(of: crlf, in: i..<body.endIndex) else { return (out, false) }
        // "1a3f" or "1a3f;name=value"
        let line = String(decoding: body[i..<eol.lowerBound], as: UTF8.self)
        guard let size = Int(line.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "", radix: 16), size >= 0 else { return (out, false) }
        i = eol.upperBound
        if size == 0 {
            // optional trailer lines, then a blank line
            let rest = body[i...]
            return (out, rest.starts(with: crlf) || rest.range(of: Data("\r\n\r\n".utf8)) != nil)
        }
        let end = size > body.endIndex - i ? body.endIndex : i + size
        out.append(body[i..<end])
        if end - i < size { return (out, false) }
        i = end
        if body[i...].starts(with: crlf) { i += 2 } else if body.endIndex - i < 2 { return (out, false) }
    }
}

/// One short conversation over TCP: each request is sent in turn and whatever comes back is collected.
/// `whole` keeps reading until the far end stops (HTTP bodies); otherwise reading stops at the end of the headers.
func exchange(_ ip: UInt32, _ port: UInt16, _ requests: [Data], timeout: Double = 1.5, whole: Bool = false) -> [Data] {
    let fd = socket(AF_INET, kStream, 0)
    guard fd >= 0 else { return [] }
    defer { close(fd) }
    quietPipe(fd)
    let fl = fcntl(fd, F_GETFL, 0)
    _ = fcntl(fd, F_SETFL, fl | O_NONBLOCK)
    var a = sockaddrIn(ip, port)
    let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    if r != 0 {
        guard errno == EINPROGRESS else { return [] }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { return [] }
        var err: Int32 = 0
        var el = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &el)
        guard err == 0 else { return [] }
    }
    _ = fcntl(fd, F_SETFL, fl)
    var out = [Data]()
    let sep = Data("\r\n\r\n".utf8)
    for q in requests {
        guard tcpSend(fd, q) else { break }
        var got = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        let end = now() + timeout
        while got.count < (whole ? 4_000_000 : 48_000) {      // a recorder's stream list runs to hundreds of kilobytes
            let left = end - now()
            if left <= 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, Int32(left * 1000)) <= 0 { break }
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            got.append(contentsOf: buf[0..<n])
            if !whole, got.range(of: sep) != nil { break }
            // an answer that says how long it is is not waited on past that, whether or not the camera closes the connection
            if whole, httpAnswerComplete(got) { break }
        }
        out.append(got)
        if got.isEmpty { break }
    }
    return out
}

/// MAC addresses the Mac has learned for local addresses (after a sweep every live host is in this table).
func arpTable() -> [UInt32: String] {
    #if os(Linux)
    // IP address  HW type  Flags  HW address  Mask  Device
    var table = [UInt32: String]()
    // read to the end by hand: files under /proc report a size of zero, and reading "the whole file" by size stops early
    let raw = FileHandle(forReadingAtPath: "/proc/net/arp")?.readDataToEndOfFile() ?? Data()
    for line in String(decoding: raw, as: UTF8.self).split(separator: "\n").dropFirst() {
        let f = line.split(separator: " ", omittingEmptySubsequences: true)
        if f.count >= 4, let ip = ipValue(String(f[0])), f[3] != "00:00:00:00:00:00" { table[ip] = f[3].lowercased() }
    }
    return table
    #elseif os(iOS) || os(tvOS) || os(visionOS)
    // a phone cannot read the table: cameras are then matched by address alone
    return [:]
    #else
    // asked of the system directly: inside the App Store's sandbox the arp program is told nothing
    let known = neighbours()
    if !known.isEmpty || ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil { return known }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
    p.arguments = ["-an"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return [:] }
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    var out = [UInt32: String]()
    for line in text.split(separator: "\n") {
        // ? (192.168.1.10) at a4:14:37:xx:xx:xx on en0 ifscope [ethernet]
        guard let o = line.firstIndex(of: "("), let c = line.firstIndex(of: ")"), let ip = ipValue(String(line[line.index(after: o)..<c])) else { continue }
        let rest = line[c...].split(separator: " ")
        guard rest.count > 2, rest[1] == "at", rest[2].contains(":") else { continue }
        let mac = rest[2].split(separator: ":").map { $0.count == 1 ? "0" + $0 : String($0) }.joined(separator: ":")
        out[ip] = mac.lowercased()
    }
    return out
    #endif
}

#if os(macOS)
/// The system's table of the devices this Mac has spoken to, read as `arp -an` reads it.
func neighbours() -> [UInt32: String] {
    var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, 0x400]       // RTF_LLINFO: the entries with a hardware address
    var size = 0
    guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return [:] }
    size += 8192                                                                  // it may have grown by the time it is read
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 6, &buf, &size, nil, 0) == 0 else { return [:] }
    return neighbours(in: Array(buf[0..<min(size, buf.count)]))
}

/// Reads such a table: for each entry a header, the address (sockaddr_in), then the hardware address (sockaddr_dl).
func neighbours(in b: [UInt8]) -> [UInt32: String] {
    var out = [UInt32: String]()
    let head = MemoryLayout<rt_msghdr>.size
    var at = 0
    while at + head < b.count {
        let length = Int(b[at]) | Int(b[at + 1]) << 8
        guard length > 0, at + length <= b.count else { break }
        defer { at += length }
        let sin = at + head, end = at + length
        guard sin + 8 <= end, b[sin + 1] == UInt8(AF_INET) else { continue }
        let sdl = sin + max((Int(b[sin]) + 3) & ~3, 4)
        guard sdl + 8 <= end, b[sdl + 1] == UInt8(AF_LINK), b[sdl + 6] == 6 else { continue }
        let mac = sdl + 8 + Int(b[sdl + 5])
        guard mac + 6 <= end else { continue }
        let ip = UInt32(b[sin + 4]) << 24 | UInt32(b[sin + 5]) << 16 | UInt32(b[sin + 6]) << 8 | UInt32(b[sin + 7])
        out[ip] = b[mac..<(mac + 6)].map { String(format: "%02x", $0) }.joined(separator: ":")
    }
    return out
}
#endif

/// Opens a TCP connection, giving up after `timeout` seconds. Returns the socket, or -1.
func connectTCP(_ ip: UInt32, _ port: UInt16, timeout: Double) -> Int32 {
    let s = socket(AF_INET, kStream, 0)
    guard s >= 0 else { return -1 }
    quietPipe(s)
    let fl = fcntl(s, F_GETFL, 0)
    _ = fcntl(s, F_SETFL, fl | O_NONBLOCK)
    var a = sockaddrIn(ip, port)
    let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    if r != 0 {
        var ok = false
        if errno == EINPROGRESS {
            var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
            if poll(&pfd, 1, Int32(timeout * 1000)) > 0 {
                var err: Int32 = 0
                var el = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &el)
                ok = err == 0
            }
        }
        if !ok { close(s); return -1 }
    }
    _ = fcntl(s, F_SETFL, fl)
    return s
}

/// The IPv4 address of a host given by name or by number.
func resolveIPv4(_ host: String) -> UInt32? {
    if let v = ipValue(host) { return v }
    var hints = addrinfo()
    hints.ai_family = AF_INET
    hints.ai_socktype = kStream
    var res: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return nil }
    defer { freeaddrinfo(res) }
    guard let sa = first.pointee.ai_addr else { return nil }
    return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
}

/// Stops a socket so that a thread waiting on it wakes up, then closes it.
func shutClose(_ fd: Int32) { shutdown(fd, Int32(2)); close(fd) }

/// How long a read may wait before it gives up (so a camera that falls silent is noticed).
func setReadTimeout(_ fd: Int32, seconds: Int) {
    var tv = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
}

/// One TCP connection kept open for a short question-and-answer exchange (an RTSP login needs two turns on the same connection).
final class TCPConn {
    private let fd: Int32
    private let timeout: Double

    init?(_ ip: UInt32, _ port: UInt16, timeout: Double = 3) {
        let s = socket(AF_INET, kStream, 0)
        guard s >= 0 else { return nil }
        quietPipe(s)
        let fl = fcntl(s, F_GETFL, 0)
        _ = fcntl(s, F_SETFL, fl | O_NONBLOCK)
        var a = sockaddrIn(ip, port)
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r != 0 {
            var ok = false
            if errno == EINPROGRESS {
                var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
                if poll(&pfd, 1, Int32(timeout * 1000)) > 0 {
                    var err: Int32 = 0
                    var el = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &el)
                    ok = err == 0
                }
            }
            if !ok { close(s); return nil }
        }
        _ = fcntl(s, F_SETFL, fl)
        fd = s
        self.timeout = timeout
    }

    deinit { close(fd) }

    /// Sends a request and returns the reply: headers, and the body when the headers give its length.
    func ask(_ q: Data) -> String {
        guard tcpSend(fd, q) else { return "" }
        var got = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        let end = Date().timeIntervalSince1970 + timeout
        let sep = Data("\r\n\r\n".utf8)
        var need: Int?
        while got.count < 200_000 {
            if let n = need, got.count >= n { break }
            let left = end - Date().timeIntervalSince1970
            if left <= 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, Int32(left * 1000)) <= 0 { break }
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            got.append(contentsOf: buf[0..<n])
            if need == nil, let r = got.range(of: sep) {
                let head = String(decoding: got[..<r.lowerBound], as: UTF8.self)
                let len = headerValues("Content-Length", head).first.flatMap { Int($0) } ?? 0
                need = r.upperBound + len
            }
        }
        return String(decoding: got, as: UTF8.self)
    }
}

// MARK: listening (the server's side of a connection)

/// Opens a listening TCP socket on `port`. `loopbackOnly` accepts connections from this machine alone.
public func listenTCP(port: UInt16, loopbackOnly: Bool) -> Int32 {
    let s = socket(AF_INET, kStream, 0)
    guard s >= 0 else { return -1 }
    var one: Int32 = 1
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
    var a = sockaddrIn(loopbackOnly ? 0x7f00_0001 : 0, port)
    let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    guard r == 0, listen(s, 64) == 0 else { close(s); return -1 }
    return s
}

/// Waits for the next incoming connection. Returns its socket and the caller's address, or nil when the listener closed.
/// `sendTimeout`: a write that makes no progress for this many seconds fails, so a viewer that has stopped reading (a
/// stalled player, a laptop gone to sleep) lets go of its connection instead of holding a thread and its memory for ever.
public func acceptTCP(_ listener: Int32, sendTimeout: Int = 30) -> (fd: Int32, from: String)? {
    var src = sockaddr_in()
    var sl = socklen_t(MemoryLayout<sockaddr_in>.size)
    let fd = withUnsafeMutablePointer(to: &src) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listener, $0, &sl) } }
    guard fd >= 0 else { return nil }
    quietPipe(fd)
    var tv = timeval(tv_sec: sendTimeout, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    keepAlive(fd)
    return (fd, ipString(UInt32(bigEndian: src.sin_addr.s_addr)))
}

/// Asks the system to check a quiet connection now and then (after a minute of quiet, every 15 s, four times), so a
/// viewer that vanished without a word (power cut, Wi-Fi lost) is noticed even while nothing is being written to it.
func keepAlive(_ fd: Int32) {
    func set(_ level: Int32, _ name: Int32, _ value: Int32) {
        var v = value
        setsockopt(fd, level, name, &v, socklen_t(MemoryLayout<Int32>.size))
    }
    set(SOL_SOCKET, SO_KEEPALIVE, 1)
    let tcp = Int32(IPPROTO_TCP)
    #if canImport(Darwin)
    set(tcp, TCP_KEEPALIVE, 60)
    #else
    set(tcp, Int32(TCP_KEEPIDLE), 60)
    #endif
    set(tcp, Int32(TCP_KEEPINTVL), 15)
    set(tcp, Int32(TCP_KEEPCNT), 4)
}

/// Reads up to `max` bytes, waiting at most `timeout` seconds. nil when the other side has gone.
public func tcpRead(_ fd: Int32, max: Int = 16384, timeout: Double = 15) -> Data? {
    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { return nil }
    var buf = [UInt8](repeating: 0, count: max)
    let n = recv(fd, &buf, max, 0)
    return n > 0 ? Data(buf[0..<n]) : nil
}

public func tcpWrite(_ fd: Int32, _ data: Data) -> Bool { tcpSend(fd, data) }
public func tcpClose(_ fd: Int32) { shutClose(fd) }
