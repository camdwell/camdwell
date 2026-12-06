import Foundation

/// What is kept in the Keychain for one Camdwell server: where it is, its password, and (when Cloudflare Access
/// stands in front of it) the service token that lets an app through.
struct ServerAccount: Codable {
    var base: String
    var password: String
    var accessID: String?
    var accessSecret: String?
}

/// Talks to a Camdwell server over its web address, for watching from anywhere. The server's own password signs in;
/// the browser's sign-in cookie is kept by the system and sent with every request, including the video.
final class ServerLink {
    static let shared = ServerLink()
    enum Outcome: Equatable { case ok, wrongPassword, locked, needsSetup, access, unreachable(String) }

    private let lock = NSLock()
    private var cache = [String: ServerAccount]()
    /// Servers that refused the saved password (or are shutting sign-ins out): one flag per server, so twelve tiles
    /// do not send twelve wrong sign-ins against the server's limit of five. Cleared when a new password is saved.
    private var refusals = [String: (Outcome, Date)]()
    /// Sign-ins on their way, per server: a second caller waits for the one request and shares its answer.
    private final class Waiter { let done = DispatchSemaphore(value: 0); var out = Outcome.unreachable("The sign-in did not finish.") }
    private var flights = [String: [Waiter]]()
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    /// "camdwell.example.net" becomes "https://camdwell.example.net"; a bare local address is taken as plain http.
    static func tidy(_ typed: String) -> String {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty else { return "" }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            let host = s.split(separator: ":").first.map(String.init) ?? s
            let local = host.split(separator: ".").count == 4 && host.allSatisfy { $0.isNumber || $0 == "." }
            s = (local ? "http://" : "https://") + s
        }
        return s
    }

    /// The part of an address that names the server: scheme, host and port.
    static func base(of url: URL) -> String {
        var s = (url.scheme ?? "https") + "://" + (url.host ?? "")
        if let p = url.port { s += ":\(p)" }
        return s
    }
    private static func key(_ base: String) -> String { "server:" + base }

    func account(_ base: String) -> ServerAccount? {
        lock.lock(); defer { lock.unlock() }
        if let a = cache[base] { return a }
        guard let d = Keychain.load(ServerLink.key(base)), let a = try? JSONDecoder().decode(ServerAccount.self, from: d) else { return nil }
        cache[base] = a
        return a
    }

    @discardableResult func save(_ a: ServerAccount) -> Bool {
        guard let d = try? JSONEncoder().encode(a), Keychain.save(ServerLink.key(a.base), d) else { return false }
        lock.lock(); cache[a.base] = a; refusals[a.base] = nil; lock.unlock()      // a newly saved password gets its chance
        UserDefaults.standard.set(a.base, forKey: "serverBase")           // the form opens on the server last set up
        return true
    }

    func forget(_ base: String) {
        Keychain.delete(ServerLink.key(base))
        lock.lock(); cache[base] = nil; refusals[base] = nil; lock.unlock()
        if let u = URL(string: base) { for c in HTTPCookieStorage.shared.cookies(for: u) ?? [] { HTTPCookieStorage.shared.deleteCookie(c) } }
    }

    /// A request to the server, carrying the Cloudflare Access service token when one is saved for it.
    func request(_ url: URL, method: String = "GET", body: [String: Any]? = nil) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        if let a = account(ServerLink.base(of: url)), let id = a.accessID, let secret = a.accessSecret, !id.isEmpty, !secret.isEmpty {
            r.setValue(id, forHTTPHeaderField: "CF-Access-Client-Id")
            r.setValue(secret, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
        if let body { r.httpBody = try? JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }

    /// True when an answer came from Cloudflare Access's sign-in page and not from the server.
    static func isAccess(_ u: URL?) -> Bool { (u?.host ?? "").hasSuffix("cloudflareaccess.com") }

    private func send(_ r: URLRequest) -> (status: Int, data: Data, from: URL?, error: String) {
        let done = DispatchSemaphore(value: 0)
        var out = (status: 0, data: Data(), from: URL?.none, error: "")
        session.dataTask(with: r) { d, resp, e in
            out = ((resp as? HTTPURLResponse)?.statusCode ?? 0, d ?? Data(), resp?.url, e?.localizedDescription ?? "")
            done.signal()
        }.resume()
        done.wait()
        return out
    }

    /// What the server said when it refused the saved password, if it has; nil when nothing is remembered.
    /// A lock-out is forgotten after five minutes, as the server forgets it; a wrong password only by saving a new one.
    func refusal(_ base: String) -> Outcome? {
        lock.lock(); defer { lock.unlock() }
        guard let (o, at) = refusals[base] else { return nil }
        if o == .locked, Date().timeIntervalSince(at) > 300 { refusals[base] = nil; return nil }
        return o
    }

    /// Signs in with the saved password. Waits on the network: never call it on the main thread.
    /// After a refusal it answers at once, without asking the server again; callers at the same time share one request.
    func signIn(_ base: String) -> Outcome {
        if let o = refusal(base) { return o }
        lock.lock()
        if flights[base] != nil {
            let w = Waiter(); flights[base]!.append(w); lock.unlock()
            w.done.wait()
            return w.out
        }
        flights[base] = []
        lock.unlock()
        let out = signInNow(base)
        lock.lock()
        if out == .wrongPassword || out == .locked { refusals[base] = (out, Date()) }
        let waiting = flights[base] ?? []; flights[base] = nil
        lock.unlock()
        for w in waiting { w.out = out; w.done.signal() }
        return out
    }

    private func signInNow(_ base: String) -> Outcome {
        guard let a = account(base), let u = URL(string: base + "/api/signin") else { return .unreachable("No password is saved for this server.") }
        let r = send(request(u, method: "POST", body: ["password": a.password, "remember": true]))
        if ServerLink.isAccess(r.from) { return .access }
        switch r.status {
        case 200: return .ok
        case 401: return .wrongPassword
        case 429: return .locked
        case 0: return .unreachable(r.error.isEmpty ? "The server did not answer." : r.error)
        case 403 where String(decoding: r.data.prefix(4000), as: UTF8.self).lowercased().contains("cloudflare"): return .access
        default: return .unreachable("The address answered \(r.status), which is not a Camdwell server's answer.")
        }
    }

    /// One call to the server's interface, signing in first when it asks. Waits on the network.
    func call(_ base: String, _ path: String, method: String = "GET", body: [String: Any]? = nil) -> (status: Int, json: [String: Any]) {
        guard let u = URL(string: base + path) else { return (0, [:]) }
        var r = send(request(u, method: method, body: body))
        if r.status == 401, signIn(base) == .ok { r = send(request(u, method: method, body: body)) }
        return (r.status, (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any] ?? [:])
    }

    /// The server's cameras. Signs in when needed.
    func cameras(_ base: String) -> (Outcome, [[String: Any]]) {
        guard let u = URL(string: base + "/api/state") else { return (.unreachable("That is not an address."), []) }
        for attempt in 0..<2 {
            let r = send(request(u))
            if ServerLink.isAccess(r.from) { return (.access, []) }
            guard r.status == 200, let j = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any], j["version"] != nil else {
                if r.status == 403, String(decoding: r.data.prefix(4000), as: UTF8.self).lowercased().contains("cloudflare") { return (.access, []) }
                return (.unreachable(r.status == 0 ? (r.error.isEmpty ? "The server did not answer." : r.error) : "No Camdwell server answered at that address."), [])
            }
            if j["needsSetup"] as? Bool == true { return (.needsSetup, []) }
            if j["signedIn"] as? Bool == true { return (.ok, j["cameras"] as? [[String: Any]] ?? []) }
            if attempt == 0 { let s = signIn(base); if s != .ok { return (s, []) } }
        }
        return (.unreachable("The server did not keep the sign-in."), [])
    }
}
