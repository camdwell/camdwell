import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CamKit

/// Whether Camdwell is doing its job, said three ways: an address that is told when something goes wrong and when
/// it is right again (Home Assistant, n8n), an address a monitor can ask (Uptime Kuma), and figures for Prometheus.
///
/// The judging itself is in CamKit (Health.swift), on plain values, so that each fault can be tested by itself.

/// News waiting for the alert address: one call at a time, in order, and a piece of news stays in line until the
/// address has taken it. So a camera cabinet losing power (twenty faults in one look) is twenty calls one after
/// another, not twenty at once, and an address that is away for a while hears all of it when it is back.
final class AlertPost {
    private let lock = NSLock()
    private var waiting = [[String: Any]]()
    private var busy = false

    func add(_ body: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        waiting.append(body)
        if waiting.count > 200 { waiting.removeFirst(waiting.count - 200) }      // an address away for days does not fill the memory
    }
    func clear() { lock.lock(); waiting = []; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return waiting.count }

    /// Sends the first in line, and the next when that one was taken. One that was not taken waits for the next look.
    func pump(_ server: Server) {
        lock.lock()
        guard !busy, let first = waiting.first else { lock.unlock(); return }
        busy = true
        lock.unlock()
        let mark = first["time"] as? Double, what = first["what"] as? String, text = first["text"] as? String
        server.alertSend(first) { [weak self, weak server] ok in
            guard let self else { return }
            self.lock.lock()
            self.busy = false
            // the one that was sent, if it is still the first (the line may have been emptied meanwhile)
            if ok, let f = self.waiting.first, f["time"] as? Double == mark, f["what"] as? String == what, f["text"] as? String == text { self.waiting.removeFirst() }
            let more = ok && !self.waiting.isEmpty
            self.lock.unlock()
            if more, let server { server.alertPost.pump(server) }
        }
    }
}

extension Server {
    static let version = "0.5.11"
    /// For tests only: CAMDWELL_HEALTH_HURRY=60 looks every half second and counts a second as a minute of waiting.
    static let hurry: Double = { let v = Double(ProcessInfo.processInfo.environment["CAMDWELL_HEALTH_HURRY"] ?? "") ?? 1; return v.isFinite ? min(max(v, 1), 600) : 1 }()
    static var healthEvery: Double { max(0.25, 30 / hurry) }

    /// What someone signed in with the watching password may ask for: pictures, sound and the past, and signing out.
    static func viewerMay(_ method: String, _ path: String) -> Bool {
        if method == "POST" { return path == "/api/signout" }
        guard method == "GET" else { return false }
        // (/api/recording answers a watcher with the span of the recording only: see `handle`)
        if ["/mux", "/api/live-boxes", "/api/recording", "/api/footage", "/api/recordings", "/api/events", "/api/snapshots"].contains(path) { return true }
        for (pre, suf) in [("/live/", ".mp4"), ("/play/", ".mp4"), ("/preview/", ".jpg"), ("/export/", ".mp4"), ("/snapshot/", ".jpg"), ("/still/", ".jpg"), ("/event/", ".jpg"), ("/audio/", "")]
        where path.hasPrefix(pre) && path.hasSuffix(suf) { return true }
        return false
    }

    /// Whether an alert address is one that may be called: http or https, a host, and not one of Camdwell's own doors.
    static func alertAddressProblem(_ t: String) -> String? {
        guard t.count <= 500, let u = URL(string: t), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil else { return "An address to tell starts with http:// or https://" }
        return nil
    }

    /// The key a monitor shows: `?token=` or `Authorization: Bearer`. An empty key opens nothing.
    func healthKeyFits(_ r: Request) -> Bool { keyFits(r, store.current().healthToken ?? "") }

    /// The key another system shows to get a picture of a camera as it is now (`/still/<camera>.jpg`), given the
    /// same two ways. It opens that and nothing else, and the health key does not open it.
    func stillKeyFits(_ r: Request) -> Bool { keyFits(r, store.current().stillToken ?? "") }

    private func keyFits(_ r: Request, _ want: String) -> Bool {
        guard !want.isEmpty else { return false }
        var got = r.query["token"] ?? ""
        if got.isEmpty, let a = r.headers["authorization"], a.lowercased().hasPrefix("bearer ") { got = String(a.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        return !got.isEmpty && sameText(got, want)
    }

    func healthAnswer(_ r: Request) {
        let f = healthFacts(), p = alerts.current
        // a monitor that only looks at the status still learns of trouble
        json(r, HealthJudge.json(f, problems: p, version: Server.version), status: p.isEmpty ? "200 OK" : "503 Service Unavailable")
    }

    func metricsAnswer(_ r: Request) {
        let f = healthFacts()
        send(r, type: "text/plain; version=0.0.4; charset=utf-8", Data(HealthJudge.metrics(f, problems: alerts.current, version: Server.version).utf8))
    }

    /// One look, every half minute: what is wrong, what has become news, and the telling of it.
    func healthLook() {
        let now = Date().timeIntervalSince1970
        let facts = healthFacts()
        let news = alerts.step(HealthJudge.problems(facts), at: now, hurry: Server.hurry, clearing: now - startedAt > 300 / Server.hurry)
        let watched = Set(facts.cams.map { $0.id })
        for p in news.raised { log("Alert: " + p.text); alertTell(p, "raised", at: now) }
        for p in news.cleared {
            // a camera taken off the list is not "right again": its fault is over because nobody is watching it
            let parts = p.key.split(separator: ":", maxSplits: 1).map(String.init)
            let gone = parts.count == 2 && ["offline", "rec-stopped", "full-stopped"].contains(parts[0]) && !watched.contains(parts[1])
            log((gone ? "No longer watched: " : "Over: ") + p.text)
            alertTell(p, "cleared", at: now, words: gone ? "\(p.camera) is no longer watched, so this is over: \(p.text)" : nil)
        }
        if !news.raised.isEmpty || !news.cleared.isEmpty { alertsKeep() }
        alertPost.pump(self)                                 // and anything the address did not take last time is tried again
    }

    /// What has been told is kept across a restart, so that its end can be told.
    static func alertsKept(_ dir: URL) -> [Problem] {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("alerts.json")) else { return [] }
        return (try? JSONDecoder().decode([Problem].self, from: d)) ?? []
    }
    func alertsKeep() {
        guard let d = try? JSONEncoder().encode(alerts.current) else { return }
        let u = store.dir.appendingPathComponent("alerts.json"), t = store.dir.appendingPathComponent("alerts.json.new")
        guard FileManager.default.createFile(atPath: t.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? FileManager.default.removeItem(at: u)
        try? FileManager.default.moveItem(at: t, to: u)
    }

    /// Puts one piece of news in line for the alert address, if there is one. With no address there is nobody to
    /// tell, and nothing is kept for later (what is still wrong is told when an address is given).
    func alertTell(_ p: Problem?, _ what: String, at t: Double, words: String? = nil) {
        if let p { homeAssistant.send(store.current().homeWebhook, kind: what, camera: p.camera, label: p.kind.rawValue, time: t) }
        guard !(store.current().alertAddress ?? "").isEmpty else { return }
        var body: [String: Any] = ["what": what, "time": t, "server": ProcessInfo.processInfo.hostName]
        if let p {
            body["kind"] = p.kind.rawValue; body["camera"] = p.camera
            body["text"] = words ?? (what == "cleared" ? "Right again: " + p.text : p.text)
        } else { body["kind"] = "test"; body["camera"] = ""; body["text"] = "This is a test from Camdwell." }
        alertPost.add(body)
        alertPost.pump(self)
    }

    /// One call to the alert address: five seconds from when it starts, no redirects, no cookies. `done` hears
    /// whether the address took it (any 2xx answer).
    func alertSend(_ body: [String: Any], done: @escaping (Bool) -> Void) {
        guard let address = store.current().alertAddress, !address.isEmpty, let u = URL(string: address), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { done(false); return }
        var q = URLRequest(url: u, timeoutInterval: 5)
        q.httpShouldHandleCookies = false
        q.httpMethod = "POST"
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        q.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let desk = alerts, host = u.host ?? "the address"
        let task = HookTell.session.dataTask(with: q) { _, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ok = err == nil && (200..<300).contains(code)
            // only the host is written down: the rest of the address may hold a key
            desk.said(ok ? "told \(host) (\(code))" : "could not tell \(host): \(err?.localizedDescription ?? "it answered \(code)"). It will be tried again.", at: Date().timeIntervalSince1970)
            done(ok)
        }
        task.resume()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [weak task] in task?.cancel() }
    }

    func alertsJSON() -> [String: Any] {
        let s = store.current()
        return ["address": s.alertAddress ?? "", "healthToken": s.healthToken ?? "", "stillToken": s.stillToken ?? "", "viewer": !(s.viewerHash ?? "").isEmpty,
                "problems": alerts.current.map { $0.json }, "history": alerts.recent, "waiting": alertPost.count, "now": Date().timeIntervalSince1970]
    }

    /// {"address": "..."} (empty = tell no one), {"test": true}, {"healthToken": true} (a new key; the old one stops working)
    /// or {"healthToken": false} (no key: the health address answers no one), and {"stillToken": true or false}, the
    /// same for the key to a camera's picture of the moment.
    func alertsPOST(_ r: Request) {
        let b = body(r)
        if let a = b["address"] as? String {
            let t = a.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { store.updateSettings { $0.alertAddress = nil }; alertPost.clear() }
            else {
                if let why = Server.alertAddressProblem(t) { fail(r, "400 Bad Request", why); return }
                if let u = URL(string: t), u.path.lowercased().hasPrefix(Server.hookPath.lowercased()) { fail(r, "400 Bad Request", "That is a detection address, not one to tell of trouble."); return }
                let was = store.current().alertAddress ?? ""
                store.updateSettings { $0.alertAddress = t }
                // a new address hears what is wrong now: it was not there when that was told
                if was != t { alertPost.clear(); let now = Date().timeIntervalSince1970; for p in alerts.current { alertTell(p, "raised", at: now) } }
            }
        } else if b["test"] as? Bool == true {
            guard !(store.current().alertAddress ?? "").isEmpty else { fail(r, "400 Bad Request", "Give an address first."); return }
            alertTell(nil, "test", at: Date().timeIntervalSince1970)
        } else if let on = b["healthToken"] as? Bool {
            let t = on ? randomHex(16) : nil
            store.updateSettings { $0.healthToken = t }
        } else if let on = b["stillToken"] as? Bool {
            let t = on ? randomHex(16) : nil
            store.updateSettings { $0.stillToken = t }
        } else { fail(r, "400 Bad Request", "Nothing to do."); return }
        json(r, alertsJSON())
    }
}
