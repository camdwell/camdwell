#if os(macOS)
import Foundation
import Testing
@testable import CamKit

/// The system's table of neighbouring devices, which the App Store's copy reads itself (its sandbox lets `arp` see nothing).
struct NeighboursTests {
    private func entry(_ ip: [UInt8], _ mac: [UInt8], name: String = "en0") -> [UInt8] {
        let head = MemoryLayout<rt_msghdr>.size
        var b = [UInt8](repeating: 0, count: head)
        b += [16, UInt8(AF_INET), 0, 0] + ip + [UInt8](repeating: 0, count: 8)
        var dl = [UInt8](repeating: 0, count: 20)
        dl[0] = 20; dl[1] = UInt8(AF_LINK); dl[5] = UInt8(name.utf8.count); dl[6] = UInt8(mac.count)
        for (i, c) in (Array(name.utf8) + mac).enumerated() { dl[8 + i] = c }
        b += dl
        b[0] = UInt8(b.count & 255); b[1] = UInt8(b.count >> 8)
        return b
    }

    @Test func readsEachEntryAndPassesOverOnesWithoutAnAddress() {
        let t = entry([192, 168, 1, 5], [1, 2, 0xab, 4, 5, 6]) + entry([192, 168, 1, 6], []) + entry([10, 0, 0, 1], [9, 8, 7, 6, 5, 4], name: "utun10")
        #expect(neighbours(in: t) == [0xc0a80105: "01:02:ab:04:05:06", 0x0a000001: "09:08:07:06:05:04"])
    }

    @Test func damagedTablesAreSafe() {
        let t = entry([192, 168, 1, 5], [1, 2, 3, 4, 5, 6])
        for n in 0..<t.count { #expect(neighbours(in: Array(t[0..<n])).isEmpty) }
        for i in 0..<t.count { var b = t; b[i] = 255; _ = neighbours(in: b) }
    }

    /// What `arp -an` lists is what is read here (devices come and go, so nearly all is enough).
    @Test func agreesWithArp() throws {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/arp"); p.arguments = ["-an"]; p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        let mine = neighbours()
        var same = 0, other = 0
        for line in text.split(separator: "\n") {
            let w = line.split(separator: " ")
            guard w.count > 3, w[3].contains(":"), let ip = ipValue(String(w[1].dropFirst().dropLast())) else { continue }
            let mac = w[3].split(separator: ":").map { $0.count == 1 ? "0" + $0 : String($0) }.joined(separator: ":")
            if mine[ip] == mac { same += 1 } else { other += 1 }
        }
        #expect(other <= max(2, same / 10))
    }
}
#endif
