import Foundation
import CamKit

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
final class ServerLink: NSObject {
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
    /// Made once, before anything can ask (requests come from several queues at once).
    private var session: URLSession!
    /// For the few questions a server can take minutes over: what it holds, and where it has footage. It reads
    /// through its recording the first time it is asked, and goes on doing so when the asker gives up, so that an
    /// asker who waits gets the answer and one who does not only has to ask again.
    private var patient: URLSession!
    /// How long such a question may go without an answer.
    static let longWait: TimeInterval = 300

    override init() {
        super.init()
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        let p = URLSessionConfiguration.default
        p.timeoutIntervalForRequest = ServerLink.longWait
        p.requestCachePolicy = .reloadIgnoringLocalCacheData
        patient = URLSession(configuration: p, delegate: self, delegateQueue: nil)
    }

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
    static func isAccess(_ u: URL?) -> Bool {
        let h = (u?.host ?? "").lowercased()
        return h == "cloudflareaccess.com" || h.hasSuffix(".cloudflareaccess.com")
    }

    /// Where an answer sends the asker on to, when it is a redirect. Redirects to another address are not followed
    /// (see `ServerRedirectPolicy`), so this is how one to Cloudflare Access's sign-in page is still recognised.
    static func redirectTarget(_ r: URLResponse?) -> URL? {
        guard let h = r as? HTTPURLResponse, (300..<400).contains(h.statusCode), let to = h.value(forHTTPHeaderField: "Location") else { return nil }
        return URL(string: to, relativeTo: h.url)?.absoluteURL
    }

    private func send(_ asked: URLRequest, patiently: Bool = false) -> (status: Int, data: Data, from: URL?, error: String, timedOut: Bool) {
        let done = DispatchSemaphore(value: 0)
        var out = (status: 0, data: Data(), from: URL?.none, error: "", timedOut: false)
        var r = asked
        if patiently { r.timeoutInterval = ServerLink.longWait }       // the request's own limit is a minute otherwise
        (patiently ? patient! : session!).dataTask(with: r) { d, resp, e in
            // an answer that Cloudflare Access turned towards its sign-in page counts as having come from there
            let access = ServerLink.redirectTarget(resp).flatMap { ServerLink.isAccess($0) ? $0 : nil }
            out = ((resp as? HTTPURLResponse)?.statusCode ?? 0, d ?? Data(), access ?? resp?.url, e?.localizedDescription ?? "",
                   (e as? URLError)?.code == .timedOut)
            done.signal()
        }.resume()
        done.wait()
        return out
    }

    /// The download under way, so that it can be called off; and whether it was.
    private var downloading: URLSessionDownloadTask?
    private var calledOff = false
    private let downloadLock = NSLock()
    static let calledOffWords = "It was cancelled."

    /// Calls off the download under way: `download` then answers `calledOffWords`.
    func cancelDownload() {
        downloadLock.lock()
        calledOff = true
        let t = downloading
        downloadLock.unlock()
        t?.cancel()
    }

    /// Saves what the server sends at `path` into a file, signing in first when it asks. A clip can be large, so it
    /// goes to disk as it comes rather than into memory. Waits on the network: never call it on the main thread.
    /// Returns nil when the file was saved, else why not, in words for the user.
    func download(_ base: String, _ path: String, to dest: URL) -> String? {
        guard let u = URL(string: base + path) else { return "That is not an address." }
        let fm = FileManager.default
        downloadLock.lock(); calledOff = false; downloadLock.unlock()
        for attempt in 0..<2 {
            let done = DispatchSemaphore(value: 0)
            var file: URL?, mime: String?, status = 0, error = ""
            let task = session.downloadTask(with: request(u)) { tmp, resp, e in
                // the system deletes its own copy as soon as this returns, so it is moved aside first
                if let tmp {
                    let kept = fm.temporaryDirectory.appendingPathComponent("camdwell-download-" + UUID().uuidString)
                    if (try? fm.moveItem(at: tmp, to: kept)) != nil { file = kept }
                }
                status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                mime = resp?.mimeType
                error = e?.localizedDescription ?? ""
                done.signal()
            }
            downloadLock.lock()
            let off = calledOff
            if !off { downloading = task }
            downloadLock.unlock()
            if off { return ServerLink.calledOffWords }
            task.resume()
            done.wait()
            downloadLock.lock()
            downloading = nil
            let stopped = calledOff
            downloadLock.unlock()
            if stopped { if let file { try? fm.removeItem(at: file) }; return ServerLink.calledOffWords }
            if status == 401, attempt == 0, signIn(base) == .ok { if let file { try? fm.removeItem(at: file) }; continue }
            defer { if let file { try? fm.removeItem(at: file) } }
            if !error.isEmpty { return error }
            guard status == 200 else {
                // Only read small server errors into memory.
                if let file, let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 10_000,
                   let d = try? Data(contentsOf: file),
                   let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let e = j["error"] as? String { return e }
                return status == 0 ? "The server did not answer." : "The server answered \(status)."
            }
            guard let file else { return "The downloaded clip could not be kept on disk." }
            do {
                try VaultCursor.saveExport(file, mime: mime, to: dest)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        return "The server did not keep the sign-in."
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

    /// As `call`, for a question the server may need minutes for (see `patient`): it waits that long. `slow` says
    /// that no answer came in that time, or that something in between stopped waiting for the server (a gateway's
    /// 504, Cloudflare's 524). Such a server can be reached and is still at work, which is not one that is away:
    /// so a server that does not answer a quick question first is not waited for, and one that has stopped
    /// answering by the end of the wait is not called slow.
    func callPatiently(_ base: String, _ path: String) -> (status: Int, json: [String: Any], slow: Bool) {
        guard let u = URL(string: base + path), answers(base) else { return (0, [:], false) }
        var r = send(request(u), patiently: true)
        if r.status == 401, signIn(base) == .ok { r = send(request(u), patiently: true) }
        let slow = ServerLink.slow(r.status, timedOut: r.timedOut) && (r.status != 0 || answers(base))
        return (r.status, (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any] ?? [:], slow)
    }

    /// Whether anything answers at the server's address just now (whatever it says).
    private func answers(_ base: String) -> Bool {
        guard let u = URL(string: base + "/api/state") else { return false }
        return send(request(u)).status != 0
    }

    /// Whether an answer, or the lack of one, means the server was reached and had not finished.
    static func slow(_ status: Int, timedOut: Bool) -> Bool { (status == 0 && timedOut) || status == 504 || status == 524 }

    /// Fetches a small server image, signing in once if the saved session has expired.
    /// Call from a background queue because the request waits for the network.
    func image(_ base: String, _ path: String) -> Data? {
        guard let u = URL(string: base + path) else { return nil }
        var r = send(request(u))
        if r.status == 401, signIn(base) == .ok { r = send(request(u)) }
        guard r.status == 200, r.data.count > 100, r.data.prefix(2) == Data([0xff, 0xd8]) else { return nil }
        return r.data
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

extension ServerLink: URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(ServerRedirectPolicy.allows(from: response.url, to: request.url) ? request : nil)
    }
}

extension Library {
    static func count(_ n: Int) -> String { n == 1 ? "1 camera" : "\(n) cameras" }

    /// Saves a server's account, asks the server for its cameras and puts them on the walls. Waits on the network:
    /// never call it on the main thread. `refused` is true when the same details should not be tried again unchanged.
    func connect(server a: ServerAccount) -> (ok: Bool, text: String, refused: Bool) {
        let had = ServerLink.shared.account(a.base)
        guard ServerLink.shared.save(a) else { return (false, "The password could not be saved on this device.", false) }
        let (r, list) = ServerLink.shared.cameras(a.base)
        if r != .ok { if let had { ServerLink.shared.save(had) } else { ServerLink.shared.forget(a.base) } }
        switch r {
        case .ok:
            var n = (added: 0, removed: 0)
            var onWalls = ""
            DispatchQueue.main.sync {
                n = syncServer(a.base, list)
                // say plainly which walls the server's cameras are on
                let mine = Set(cameras.filter { $0.server == a.base }.map { group(of: $0) })
                let ws = walls.filter { mine.contains($0) }
                onWalls = ws.count == 1 ? " They are on the wall called \(ws[0])." : ws.isEmpty ? "" : " They are on these walls: \(ws.joined(separator: ", "))."
                // pictures the server had refused are asked for again now that it has accepted the password
                for c in cameras where c.server == a.base { Players.wall[c.id]?.retry() }
                Players.enlarged?()?.retry(server: a.base)
                // the first time, the wall the server's cameras went to is the one shown
                if n.added > 0, n.added == list.count, let c = cameras.first(where: { $0.server == a.base }) { show(wall: group(of: c)) }
            }
            return (true, list.isEmpty ? "Connected, but the server has no cameras yet." : "Connected: \(Library.count(list.count))\(n.added > 0 ? ", \(n.added) new" : "").\(onWalls)", false)
        case .wrongPassword: return (false, "The server refused that password. Nothing was saved. Change it before trying again.", true)
        case .locked: return (false, "The server is refusing sign-ins for five minutes, after too many wrong passwords.", true)
        case .needsSetup: return (false, "That server has no password yet. Open its page in a browser and choose one first.", false)
        case .access: return (false, "Cloudflare Access is in front of that address and wants a sign-in. Add a service token below.", false)
        case .unreachable(let why): return (false, why, false)
        }
    }

    /// The walls are brought into step with each server: new cameras, removed ones, changed names. Returns at once.
    func syncServers() {
        for base in servers {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let (r, list) = ServerLink.shared.cameras(base)
                // a server removed while it was being asked does not come back
                if r == .ok { DispatchQueue.main.async { if let self, self.servers.contains(base) { self.syncServer(base, list) } } }
            }
        }
    }
}
