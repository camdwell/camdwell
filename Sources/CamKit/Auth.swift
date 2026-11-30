import Foundation

/// A camera login. Never logged or printed.
public struct Credentials: Equatable {
    public var user: String
    public var password: String
    /// Whether this login may be sent to a device that asks for it unscrambled ("Basic"). Off by default: when one
    /// password is tried on everything a scan found, any device on the network could ask for it in the clear.
    public var allowPlain = false
    public init(user: String, password: String, allowPlain: Bool = false) { self.user = user; self.password = password; self.allowPlain = allowPlain }
}

func md5hex(_ s: String) -> String { hex(md5(Array(s.utf8))) }
func sha256hex(_ s: String) -> String { hex(sha256(Array(s.utf8))) }

/// The login question a camera asks (HTTP and RTSP use the same scheme).
struct AuthChallenge {
    /// The hash a Digest challenge asks for. MD5 is what is used when the challenge names none.
    enum Algorithm { case md5, md5sess, sha256, sha256sess
        var isSHA256: Bool { self == .sha256 || self == .sha256sess }
        var isSession: Bool { self == .md5sess || self == .sha256sess }
        /// The name as written in the answer.
        var name: String {
            switch self { case .md5: return "MD5"; case .md5sess: return "MD5-sess"; case .sha256: return "SHA-256"; case .sha256sess: return "SHA-256-sess" }
        }
        /// The stronger hash wins when a camera offers more than one.
        var strength: Int { isSHA256 ? 2 : 1 }
        init?(named n: String) {
            switch n.uppercased() {
            case "MD5": self = .md5
            case "MD5-SESS": self = .md5sess
            case "SHA-256": self = .sha256
            case "SHA-256-SESS": self = .sha256sess
            default: return nil
            }
        }
    }

    var digest = false
    var realm = "", nonce = "", opaque: String?, qop: String?
    var algorithm = Algorithm.md5
    /// The camera says the nonce it was sent has expired (and has sent a new one): the login itself may be right.
    var stale = false
    private var nc = 0

    private static func field(_ k: String, in line: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: k + "\\s*=\\s*(?:\"([^\"]*)\"|([^,\\s]+))", options: .caseInsensitive),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        for i in 1...2 { if let r = Range(m.range(at: i), in: line) { return String(line[r]) } }
        return nil
    }

    /// Reads one or more `WWW-Authenticate` values. Digest is preferred over Basic when both are offered, and of several
    /// Digest values the one with the strongest hash this code can answer (SHA-256 over MD5).
    init?(_ values: [String], allowPlain: Bool) {
        let digests = values.filter { $0.lowercased().hasPrefix("digest") }
        let pick: String
        if !digests.isEmpty {
            var best: (line: String, algorithm: Algorithm)?
            for v in digests {
                // a hash this code cannot compute, or a challenge with no nonce, cannot be answered
                let named = AuthChallenge.field("algorithm", in: v)
                guard let a = named == nil ? Algorithm.md5 : Algorithm(named: named!), !(AuthChallenge.field("nonce", in: v) ?? "").isEmpty else { continue }
                if best == nil || a.strength > best!.algorithm.strength { best = (v, a) }
            }
            guard let best else { return nil }
            digest = true
            algorithm = best.algorithm
            pick = best.line
        } else {
            guard allowPlain, let basic = values.first(where: { $0.lowercased().hasPrefix("basic") }) else { return nil }
            pick = basic
        }
        realm = AuthChallenge.field("realm", in: pick) ?? ""
        nonce = AuthChallenge.field("nonce", in: pick) ?? ""
        opaque = AuthChallenge.field("opaque", in: pick)
        stale = (AuthChallenge.field("stale", in: pick) ?? "").lowercased() == "true"
        if let q = AuthChallenge.field("qop", in: pick) { qop = q.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.contains("auth") ? "auth" : nil }
    }

    mutating func header(method: String, uri: String, _ c: Credentials) -> String {
        guard digest else { return "Basic " + Data("\(c.user):\(c.password)".utf8).base64EncodedString() }
        let H: (String) -> String = algorithm.isSHA256 ? sha256hex : md5hex
        let cn = String(UInt32.random(in: 0...UInt32.max), radix: 16)
        var ha1 = H("\(c.user):\(realm):\(c.password)")
        if algorithm.isSession { ha1 = H("\(ha1):\(nonce):\(cn)") }
        let ha2 = H("\(method):\(uri)")
        var h = "Digest username=\"\(c.user)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(uri)\""
        if algorithm != .md5 { h += ", algorithm=\(algorithm.name)" }
        if let qop {
            nc += 1
            let ncs = String(format: "%08x", nc)
            h += ", qop=\(qop), nc=\(ncs), cnonce=\"\(cn)\", response=\"\(H("\(ha1):\(nonce):\(ncs):\(cn):\(qop):\(ha2)"))\""
        } else {
            if algorithm.isSession { h += ", cnonce=\"\(cn)\"" }
            h += ", response=\"\(H("\(ha1):\(nonce):\(ha2)"))\""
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
