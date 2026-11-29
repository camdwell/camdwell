import Foundation
import CryptoKit

/// A camera login. Never logged or printed.
public struct Credentials: Equatable {
    public var user: String
    public var password: String
    /// Whether this login may be sent to a device that asks for it unscrambled ("Basic"). Off by default: when one
    /// password is tried on everything a scan found, any device on the network could ask for it in the clear.
    public var allowPlain = false
    public init(user: String, password: String, allowPlain: Bool = false) { self.user = user; self.password = password; self.allowPlain = allowPlain }
}

func md5hex(_ s: String) -> String { Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

/// The login question a camera asks (HTTP and RTSP use the same scheme).
struct AuthChallenge {
    var digest = false
    var realm = "", nonce = "", opaque: String?, qop: String?
    private var nc = 0

    /// Reads one or more `WWW-Authenticate` values. Digest is preferred over Basic when both are offered.
    init?(_ values: [String], allowPlain: Bool) {
        guard let pick = values.first(where: { $0.lowercased().hasPrefix("digest") })
                ?? (allowPlain ? values.first(where: { $0.lowercased().hasPrefix("basic") }) : nil) else { return nil }
        digest = pick.lowercased().hasPrefix("digest")
        func field(_ k: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: k + "\\s*=\\s*(?:\"([^\"]*)\"|([^,\\s]+))", options: .caseInsensitive),
                  let m = re.firstMatch(in: pick, range: NSRange(pick.startIndex..., in: pick)) else { return nil }
            for i in 1...2 { if let r = Range(m.range(at: i), in: pick) { return String(pick[r]) } }
            return nil
        }
        realm = field("realm") ?? ""
        nonce = field("nonce") ?? ""
        opaque = field("opaque")
        if let q = field("qop") { qop = q.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.contains("auth") ? "auth" : nil }
        if digest && nonce.isEmpty { return nil }
    }

    mutating func header(method: String, uri: String, _ c: Credentials) -> String {
        guard digest else { return "Basic " + Data("\(c.user):\(c.password)".utf8).base64EncodedString() }
        let ha1 = md5hex("\(c.user):\(realm):\(c.password)"), ha2 = md5hex("\(method):\(uri)")
        var h = "Digest username=\"\(c.user)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(uri)\""
        if let qop {
            nc += 1
            let ncs = String(format: "%08x", nc), cn = String(UInt32.random(in: 0...UInt32.max), radix: 16)
            h += ", qop=\(qop), nc=\(ncs), cnonce=\"\(cn)\", response=\"\(md5hex("\(ha1):\(nonce):\(ncs):\(cn):\(qop):\(ha2)"))\""
        } else {
            h += ", response=\"\(md5hex("\(ha1):\(nonce):\(ha2)"))\""
        }
        if let opaque { h += ", opaque=\"\(opaque)\"" }
        return h
    }
}

/// Every value of one header in a block of HTTP or RTSP response headers.
func headerValues(_ name: String, _ text: String) -> [String] {
    var out = [String]()
    for line in text.components(separatedBy: "\r\n") {
        guard let i = line.firstIndex(of: ":"), line[..<i].lowercased() == name.lowercased() else { continue }
        out.append(line[line.index(after: i)...].trimmingCharacters(in: .whitespaces))
    }
    return out
}
