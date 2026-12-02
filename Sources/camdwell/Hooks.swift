import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CamKit

/// Detections from outside, the way Surveillance Station takes them: another program (the tracker) calls a web
/// address with a rule's token, and the rule says which camera saw what. Camdwell answers at the same address and
/// in the same words as Surveillance Station, so moving the tracker over is a change of host and tokens only.
///
/// What a rule does when it fires: the moment becomes an event on that camera's timeline (or joins the one in
/// progress), with a still picture, and, if asked, another address is told about it (Home Assistant, n8n).
struct HookRule: Codable, Equatable {
    var id: String
    var name: String
    var camera: String                  // camera id
    var label: String                   // what was seen: person, vehicle, cat, dog...
    var token: String                   // 32 hex characters; the only thing the caller has to know
    var on: Bool? = nil                 // nil = on
    var snapshot: Bool? = nil           // nil = keep a still picture
    var webhook: String? = nil          // an address told about each firing (POST, JSON)
    var schedule: String? = nil         // a week of half-hour slots from Monday 00:00, local time: 336 of "1"/"0"; nil = always
    var cooldown: Double? = nil         // seconds in which more firings join the same event; nil = 8
}

/// The answer Surveillance Station gives, which the tracker reads.
enum HookAnswer {
    static let ok: [String: Any] = ["success": true]
    static let unknownToken: [String: Any] = ["success": false, "error": ["code": 105]]
}

/// What has happened to the rules since the server started, and the little state they keep.
final class HookDesk {
    private let lock = NSLock()
    private var lastFire = [String: Double]()          // rule id -> when it last made or joined an event
    private var lastEvent = [String: String]()         // rule id -> that event
    private var log = [[String: Any]]()                // newest last
    private var count = [String: Int]()                // rule id -> firings since start
    let work = DispatchQueue(label: "hooks", qos: .utility)
    /// At most two pictures are being made at once: a burst of detections must not start a crowd of decoders.
    let pictures = DispatchSemaphore(value: 2)

    func note(_ rule: HookRule, _ what: String, at t: Double, event: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        var e: [String: Any] = ["rule": rule.id, "name": rule.name, "camera": rule.camera, "label": rule.label, "time": t, "what": what]
        if let event { e["event"] = event }
        log.append(e)
        if log.count > 300 { log.removeFirst(log.count - 300) }
        count[rule.id, default: 0] += 1
    }

    var history: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return log }
    func fired(_ id: String) -> Int { lock.lock(); defer { lock.unlock() }; return count[id] ?? 0 }

    /// The event a rule made a moment ago, if it is still within its cooldown.
    func recent(_ rule: HookRule, at t: Double) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let last = lastFire[rule.id], t - last < (rule.cooldown ?? 8), t >= last else { return nil }
        return lastEvent[rule.id]
    }

    func made(_ rule: HookRule, event: String, at t: Double) {
        lock.lock(); lastFire[rule.id] = t; lastEvent[rule.id] = event; lock.unlock()
    }

    func forget(_ id: String) {
        lock.lock(); lastFire[id] = nil; lastEvent[id] = nil; count[id] = nil; lock.unlock()
    }
}

extension HookRule {
    /// Whether the rule's schedule has this moment switched on (local time, half-hour slots from Monday 00:00).
    func active(at t: Double) -> Bool {
        guard let s = schedule else { return true }
        let c = Calendar.current.dateComponents([.weekday, .hour, .minute], from: Date(timeIntervalSince1970: t))
        let day = ((c.weekday ?? 2) + 5) % 7                          // Monday 0 ... Sunday 6
        let slot = day * 48 + (c.hour ?? 0) * 2 + ((c.minute ?? 0) >= 30 ? 1 : 0)
        let chars = Array(s.utf8)
        return slot < chars.count && chars[slot] == UInt8(ascii: "1")
    }

    var json: [String: Any] {
        var o: [String: Any] = ["id": id, "name": name, "camera": camera, "label": label, "token": token, "on": on ?? true,
                                "snapshot": snapshot ?? true, "cooldown": cooldown ?? 8]
        if let webhook { o["webhook"] = webhook }
        if let schedule { o["schedule"] = schedule }
        return o
    }
}

extension Server {
    static let hookPath = "/webapi/SurveillanceStation/Webhook/Incoming/v1"

    /// The caller's side: one request with a token. Answered at once; the work is done after.
    func hookIntake(_ r: Request) {
        let token = r.query["token"] ?? ""
        let rules = store.current().hooks ?? []
        var match: HookRule?
        // every rule is compared in full, so how long this takes says nothing about how close a guess was
        for h in rules where sameText(h.token, token) { match = h }
        guard !token.isEmpty, let rule = match else { json(r, HookAnswer.unknownToken); return }
        json(r, HookAnswer.ok)
        let now = Date().timeIntervalSince1970
        hooks.work.async { [weak self] in self?.hookFire(rule, at: now) }
    }

    /// What a rule does. Hooks queue only.
    func hookFire(_ rule: HookRule, at now: Double) {
        guard rule.on ?? true else { hooks.note(rule, "switched off", at: now); return }
        guard rule.active(at: now) else { hooks.note(rule, "outside its schedule", at: now); return }
        guard let cam = store.all().first(where: { $0.id == rule.camera }) else { hooks.note(rule, "its camera has been removed", at: now); return }
        // another firing within the cooldown joins the event it made
        if let id = hooks.recent(rule, at: now), var e = events.list(from: now - 3600, to: now + 1, camera: cam.id).last(where: { $0.id == id }) {
            e.end = max(e.end, now)
            e.labels[rule.label] = 1
            events.put(e)
            hooks.made(rule, event: e.id, at: now)
            hooks.note(rule, "joined", at: now, event: e.id)
            return
        }
        // an event already going on that camera (movement, or another rule) gains the label; otherwise one begins
        var e: CamEvent
        if var going = events.list(from: now - 15, to: now + 1, camera: cam.id).last(where: { $0.end >= now - 15 }) {
            going.end = max(going.end, now)
            going.labels[rule.label] = 1
            e = going
        } else {
            e = CamEvent(id: randomHex(8), camera: cam.id, start: now, end: now, peak: 0, labels: [rule.label: 1])
        }
        events.put(e)
        hooks.made(rule, event: e.id, at: now)
        hooks.note(rule, "event", at: now, event: e.id)
        if (rule.snapshot ?? true) && !e.hasPicture { hookPicture(e.id, camera: cam.id) }
        if let w = rule.webhook, !w.isEmpty { hookTell(w, rule: rule, camera: cam, event: e, at: now) }
    }

    /// A still picture of the moment, from the best stream there is: the full-quality one when it is being recorded.
    private func hookPicture(_ id: String, camera: String) {
        guard let k = keyframe(for: camera) else { return }
        guard hooks.pictures.wait(timeout: .now()) == .success else { return }      // already two being made: this one goes without
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            defer { self.hooks.pictures.signal() }
            guard let j = FFmpeg.jpeg(codec: k.codec, sets: k.sets, nals: k.nals), self.events.picture(id, j) else { return }
            self.hooks.work.async {
                guard var e = self.events.list(from: 0, to: .greatestFiniteMagnitude, camera: camera).last(where: { $0.id == id }) else { return }
                e.hasPicture = true
                self.events.put(e)
            }
        }
    }

    /// Tells another address about a firing: a POST of JSON, five seconds to answer, never retried.
    private func hookTell(_ address: String, rule: HookRule, camera: Camera, event: CamEvent, at t: Double) {
        guard let u = URL(string: address), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return }
        var q = URLRequest(url: u, timeoutInterval: 5)
        q.httpMethod = "POST"
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["camera": camera.name, "cameraId": camera.id, "label": rule.label, "rule": rule.name,
                                   "time": t, "event": event.id, "picture": "/event/\(event.id).jpg"]
        q.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: q) { [weak self] _, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            self?.hooks.note(rule, err != nil ? "could not tell \(u.host ?? "the address"): \(err!.localizedDescription)" : "told \(u.host ?? "the address") (\(code))", at: t, event: event.id)
        }.resume()
    }

    func hooksJSON() -> [String: Any] {
        let rules = store.current().hooks ?? []
        return ["rules": rules.map { var o = $0.json; o["fired"] = hooks.fired($0.id); return o },
                "history": Array(hooks.history.suffix(100).reversed()),
                "path": Server.hookPath]
    }

    /// Changes to the rules: {"add": {...}}, {"update": {...with id}}, {"delete": id} or {"newToken": id}.
    func hooksPOST(_ r: Request) {
        let b = body(r)
        let cams = Set(store.all().map { $0.id })
        func check(_ o: [String: Any], into h: inout HookRule) -> String? {
            if let c = o["camera"] as? String { guard cams.contains(c) else { return "That camera is not here." }; h.camera = c }
            if let l = o["label"] as? String {
                let t = l.trimmingCharacters(in: .whitespaces).lowercased()
                guard (1...40).contains(t.count), t.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "_" || $0 == "-" }) else { return "A label is one or two plain words." }
                h.label = t
            }
            if let n = o["name"] as? String { h.name = String(n.trimmingCharacters(in: .whitespaces).prefix(80)) }
            if let on = o["on"] as? Bool { h.on = on }
            if let s = o["snapshot"] as? Bool { h.snapshot = s }
            if let w = o["webhook"] as? String {
                let t = w.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { h.webhook = nil }
                else {
                    guard t.count <= 500, let u = URL(string: t), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil else { return "An address to tell starts with http:// or https://" }
                    h.webhook = t
                }
            }
            if o["schedule"] is NSNull { h.schedule = nil }
            if let s = o["schedule"] as? String {
                guard s.count == 336, s.allSatisfy({ $0 == "0" || $0 == "1" }) else { return "A schedule is 336 half-hour slots of 0 or 1, from Monday 00:00." }
                h.schedule = s.allSatisfy({ $0 == "1" }) ? nil : s
            }
            if let c = o["cooldown"] as? Double { guard c >= 0, c <= 3600 else { return "The cooldown is between 0 and 3600 seconds." }; h.cooldown = c }
            return nil
        }
        var rules = store.current().hooks ?? []
        if let o = b["add"] as? [String: Any] {
            var h = HookRule(id: randomHex(6), name: "", camera: "", label: "", token: randomHex(16))
            if let why = check(o, into: &h) { fail(r, "400 Bad Request", why); return }
            guard !h.camera.isEmpty, !h.label.isEmpty else { fail(r, "400 Bad Request", "A rule needs a camera and a label."); return }
            guard rules.count < 200 else { fail(r, "400 Bad Request", "There are already 200 rules."); return }
            if h.name.isEmpty { h.name = (store.all().first { $0.id == h.camera }?.name ?? "Camera") + " " + h.label }
            rules.append(h)
        } else if let o = b["update"] as? [String: Any], let id = o["id"] as? String, let i = rules.firstIndex(where: { $0.id == id }) {
            var h = rules[i]
            if let why = check(o, into: &h) { fail(r, "400 Bad Request", why); return }
            rules[i] = h
        } else if let id = b["delete"] as? String, rules.contains(where: { $0.id == id }) {
            rules.removeAll { $0.id == id }
            hooks.forget(id)
        } else if let id = b["newToken"] as? String, let i = rules.firstIndex(where: { $0.id == id }) {
            rules[i].token = randomHex(16)               // the old token stops working at once
        } else { fail(r, "400 Bad Request", "Nothing to do."); return }
        store.updateSettings { $0.hooks = rules }
        json(r, hooksJSON())
    }
}
