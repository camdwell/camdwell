import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CamKit

/// Whether Camdwell is doing its job, said three ways: an address that is told when something goes wrong and when
/// it is right again (Home Assistant, n8n), an address a monitor can ask (Uptime Kuma), and figures for Prometheus.
///
/// The judging itself is in CamKit (Health.swift), on plain values, so that each fault can be tested by itself.

extension Server {
    static let version = "0.4.3"
    /// For tests only: CAMDWELL_HEALTH_HURRY=60 looks every half second and counts a second as a minute of waiting.
    static let hurry: Double = { let v = Double(ProcessInfo.processInfo.environment["CAMDWELL_HEALTH_HURRY"] ?? "") ?? 1; return v.isFinite ? min(max(v, 1), 600) : 1 }()
    static var healthEvery: Double { max(0.25, 30 / hurry) }

    /// What someone signed in with the watching password may ask for: pictures, sound and the past, and signing out.
    static func viewerMay(_ method: String, _ path: String) -> Bool {
        if method == "POST" { return path == "/api/signout" }
        guard method == "GET" else { return false }
        if ["/mux", "/api/recording", "/api/footage", "/api/events", "/api/snapshots"].contains(path) { return true }
        for (pre, suf) in [("/live/", ".mp4"), ("/play/", ".mp4"), ("/export/", ".mp4"), ("/snapshot/", ".jpg"), ("/event/", ".jpg"), ("/audio/", "")]
        where path.hasPrefix(pre) && path.hasSuffix(suf) { return true }
        return false
    }

    /// Whether an alert address is one that may be called: http or https, a host, and not one of Camdwell's own doors.
    static func alertAddressProblem(_ t: String) -> String? {
        guard t.count <= 500, let u = URL(string: t), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil else { return "An address to tell starts with http:// or https://" }
        return nil
    }

    /// The key a monitor shows: `?token=` or `Authorization: Bearer`. An empty key opens nothing.
    func healthKeyFits(_ r: Request) -> Bool {
        let want = store.current().healthToken ?? ""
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
        let news = alerts.step(HealthJudge.problems(healthFacts()), at: now, hurry: Server.hurry)
        for p in news.raised { log("Alert: " + p.text); alertTell(p, "raised", at: now) }
        for p in news.cleared { log("Over: " + p.text); alertTell(p, "cleared", at: now) }
    }

    /// Tells the alert address, if there is one. Five seconds, no redirects, no cookies; what came of it goes in the history.
    func alertTell(_ p: Problem?, _ what: String, at t: Double) {
        guard let address = store.current().alertAddress, !address.isEmpty, let u = URL(string: address), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return }
        var q = URLRequest(url: u, timeoutInterval: 5)
        q.httpShouldHandleCookies = false
        q.httpMethod = "POST"
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["what": what, "time": t, "server": ProcessInfo.processInfo.hostName]
        if let p {
            body["kind"] = p.kind.rawValue; body["camera"] = p.camera
            body["text"] = what == "cleared" ? "Right again: " + p.text : p.text
        } else { body["kind"] = "test"; body["camera"] = ""; body["text"] = "This is a test from Camdwell." }
        q.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let desk = alerts, host = u.host ?? "the address"
        let task = HookTell.session.dataTask(with: q) { _, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            // only the host is written down: the rest of the address may hold a key
            desk.said(err != nil ? "could not tell \(host): \(err!.localizedDescription)" : "told \(host) (\(code))", at: Date().timeIntervalSince1970)
        }
        task.resume()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [weak task] in task?.cancel() }
    }

    func alertsJSON() -> [String: Any] {
        let s = store.current()
        return ["address": s.alertAddress ?? "", "healthToken": s.healthToken ?? "", "viewer": !(s.viewerHash ?? "").isEmpty,
                "problems": alerts.current.map { $0.json }, "history": alerts.recent, "now": Date().timeIntervalSince1970]
    }

    /// {"address": "..."} (empty = tell no one), {"test": true}, {"healthToken": true} (a new key; the old one stops working)
    /// or {"healthToken": false} (no key: the health address answers no one).
    func alertsPOST(_ r: Request) {
        let b = body(r)
        if let a = b["address"] as? String {
            let t = a.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { store.updateSettings { $0.alertAddress = nil } }
            else {
                if let why = Server.alertAddressProblem(t) { fail(r, "400 Bad Request", why); return }
                if let u = URL(string: t), u.path.lowercased().hasPrefix(Server.hookPath.lowercased()) { fail(r, "400 Bad Request", "That is a detection address, not one to tell of trouble."); return }
                store.updateSettings { $0.alertAddress = t }
            }
        } else if b["test"] as? Bool == true {
            guard !(store.current().alertAddress ?? "").isEmpty else { fail(r, "400 Bad Request", "Give an address first."); return }
            alertTell(nil, "test", at: Date().timeIntervalSince1970)
        } else if let on = b["healthToken"] as? Bool {
            let t = on ? randomHex(16) : nil
            store.updateSettings { $0.healthToken = t }
        } else { fail(r, "400 Bad Request", "Nothing to do."); return }
        json(r, alertsJSON())
    }
}
