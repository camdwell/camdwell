#if DEVTOOLS
import SwiftUI
import CamKit

/// Unattended runs used while developing, driven by launch arguments (the Simulator cannot be tapped from a script).
enum DevTest {
    static let lookBackNote = Notification.Name("devLookBack")
    static let stepNote = Notification.Name("devStep")
    static let clipNote = Notification.Name("devClip")
    static let speedNote = Notification.Name("devSpeed")
    static let frameNote = Notification.Name("devFrame")
    /// `--dev-frames-gap <seconds>`: how long between the steps of `--dev-frames` (2 s when not given).
    static var frameGap: Double { arg("--dev-frames-gap").flatMap { Double($0) } ?? 2 }
    static let args = ProcessInfo.processInfo.arguments
    private static var started = false

    /// A value starting with "~/" is a path inside the app's own folder (on a real device its full path is not known beforehand).
    static func arg(_ n: String) -> String? {
        args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }.map { $0.hasPrefix("~/") ? NSHomeDirectory() + $0.dropFirst(1) : $0 }
    }

    static func say(_ s: String) {
        print("dev: " + s); fflush(stdout)
        if let p = arg("--dev-log"), let d = ("dev: " + s + "\n").data(using: .utf8) {
            if let h = FileHandle(forWritingAtPath: p) { h.seekToEndOfFile(); h.write(d); try? h.close() } else { try? d.write(to: URL(fileURLWithPath: p)) }
        }
    }

    static func start(lib: Library, setup: SetupModel, panel: @escaping (Panel?) -> Void, enlarge: @escaping (SavedCamera?) -> Void) {
        guard !started else { return }
        started = true
        if args.contains("--dev-reset") { lib.removeAll(); UserDefaults.standard.removeObject(forKey: "wall") }
        if args.contains("--dev-sound") { SoundPlayer.silent = true; UserDefaults.standard.set(true, forKey: "sound") }
        // `--dev-import <file>`: brings in a camera list, as Settings does
        if let p = arg("--dev-import") {
            if let d = try? Data(contentsOf: URL(fileURLWithPath: p)) { say("import: " + SettingsScreen.importNote(lib.importList(d))) } else { say("import: could not read \(p)") }
        }
        // `--dev-nvr-logins <file>`: stores recorder logins from a JSON file {"host":{"user":..,"pass":..}}
        if let p = arg("--dev-nvr-logins"), let d = try? Data(contentsOf: URL(fileURLWithPath: p)), let m = try? JSONDecoder().decode([String: [String: String]].self, from: d) {
            var n = 0
            for (host, cr) in m { if lib.saveNVRLogin(host: host, user: cr["user"] ?? "", password: cr["pass"] ?? "") { n += 1 } }
            say("stored \(n) recorder logins")
        }
        if let w = arg("--dev-wall") { lib.show(wall: w) }
        say("walls \(lib.walls) · showing \(lib.wall) with \(lib.visible.count) of \(lib.cameras.count) cameras · recorders \(lib.recorders.map { $0.host + ($0.saved ? "+" : "-") })")
        if let p = arg("--dev-panel").flatMap({ Panel(rawValue: $0) }) { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { panel(p) } }
        if let i = arg("--dev-enlarge").flatMap({ Int($0) }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { if i < lib.visible.count { enlarge(lib.visible[i]) } else { say("no camera \(i) on this wall") } }
        }
        // `--dev-step 1,1,-1`: with `--dev-enlarge`, moves to the next (1) or previous (-1) camera as a sideways swipe does,
        // one move every 6 s from 13 s after launch, and says what each arrived at.
        if let steps = arg("--dev-step")?.split(separator: ",").compactMap({ Int($0) }) {
            for (n, by) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 13 + Double(n) * 6) { NotificationCenter.default.post(name: stepNote, object: by) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 18 + Double(n) * 6) {
                    if let e = Players.enlarged?() { say("after step \(by): live=\(e.live) drawn=\(e.drawn)") } else { say("after step \(by): no enlarged player") }
                }
            }
        }
        // `--dev-lookback-ui <seconds ago>` presses the enlarged view's look-back controls 13 s after launch (0 = Live);
        // `--dev-skip <seconds>` then presses a skip button 14 s later.
        if let ago = arg("--dev-lookback-ui").flatMap({ Double($0) }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 13) { NotificationCenter.default.post(name: lookBackNote, object: ago) }
        }
        // `--dev-clip <seconds ago>,<length>`: with `--dev-enlarge`, 16 s after launch marks that stretch of the recording
        // and presses Save Clip.
        if let v = arg("--dev-clip")?.split(separator: ",").compactMap({ Double($0) }), v.count == 2 {
            // Also test pressing Save after the direct request has already switched routes.
            let delay = args.contains("--dev-clip-after-fallback") ? 29.0 : 16.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { NotificationCenter.default.post(name: clipNote, object: v) }
        }
        // `--dev-speed <rate>[,<rate>…]`: with `--dev-lookback-ui`, sets the playback speed 22 s after launch, and each
        // further one 8 s after the one before. `--dev-frames 1,1,-1[@<seconds>]`: steps the recording one picture forward
        // (1) or back (-1), one step every 2 s (`--dev-frames-gap`) from 30 s after launch (or from the seconds given).
        // A number other than 1 or -1 is that many steps at once. Each says what came of it.
        if let rates = arg("--dev-speed")?.split(separator: ",").compactMap({ Double($0) }) {
            for (n, r) in rates.enumerated() { DispatchQueue.main.asyncAfter(deadline: .now() + 22 + Double(n) * 8) { NotificationCenter.default.post(name: speedNote, object: r) } }
        }
        if let v = arg("--dev-frames") {
            let halves = v.split(separator: "@"), from = halves.count > 1 ? Double(halves[1]) ?? 30 : 30
            for (n, by) in (halves.first ?? "").split(separator: ",").compactMap({ Int($0) }).enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + from + Double(n) * frameGap) { NotificationCenter.default.post(name: frameNote, object: by) }
            }
        }
        if let s = arg("--dev-skip").flatMap({ Double($0) }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 27) { NotificationCenter.default.post(name: lookBackNote, object: s - 100_000) }
        }
        // `--dev-then-wall <name>`: switches to that wall 16 s after launch. `--dev-landscape <seconds>`: turns the screen on its side then.
        if let w = arg("--dev-then-wall") { DispatchQueue.main.asyncAfter(deadline: .now() + 16) { lib.show(wall: w); say("now showing \(lib.wall) with \(lib.visible.count)") } }
        if let t = arg("--dev-landscape").flatMap({ Double($0) }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { e in say("landscape refused: \(e)") }
            }
        }
        // `--dev-ops`: renames, moves, adds a stream and removes it again, through the same calls the menus make, and says what happened
        if args.contains("--dev-ops") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let c = lib.visible.first else { say("ops: no camera"); return }
                let was = c.name, home = lib.group(of: c), n = lib.cameras.count
                lib.rename(c, "Renamed Test"); let r1 = lib.cameras.first { $0.id == c.id }?.name == "Renamed Test"
                lib.rename(lib.cameras.first { $0.id == c.id }!, was)
                lib.move(c, toWall: "Test Wall"); let m1 = lib.walls.contains("Test Wall") && lib.group(of: lib.cameras.first { $0.id == c.id }!) == "Test Wall"
                lib.move(lib.cameras.first { $0.id == c.id }!, toWall: home); let m2 = !lib.walls.contains("Test Wall")
                lib.addStream(name: "Stream Test", main: "rtsp://192.168.1.26:8554/till_1", sub: "rtsp://192.168.1.26:8554/till_1_sub", wall: "Streams")
                let a1 = lib.walls.contains("Streams") && lib.cameras.count == n + 1
                lib.show(wall: "Streams")
                DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                    let live = lib.visible.first.flatMap { Players.wall[$0.id] }?.live ?? false
                    if let s = lib.visible.first { lib.remove(s) }
                    say("ops: rename \(r1) · move \(m1) · move back \(m2) · add stream \(a1) · stream live \(live) · removed \(lib.cameras.count == n) · wall after \(lib.wall)")
                }
            }
        }
        // `--dev-report <seconds>`: after that long, says how every tile on screen is doing
        if let after = arg("--dev-report").flatMap({ Double($0) }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                let on = lib.visible.compactMap { c in Players.wall[c.id].map { (c.name, $0) } }
                say("tiles connected \(on.count) of \(lib.visible.count) on the wall · live \(on.filter { $0.1.live }.count) · not connected \(lib.offline)")
                for (n, p) in on where !p.live { say("  not live: \(n): \(p.status)") }
                if let e = Players.enlarged?() { say("enlarged live=\(e.live) drawn=\(e.drawn) sound=\(e.hasSound) played=\(SoundPlayer.played) packets=\(SoundPlayer.packets) undecoded=\(SoundPlayer.undecoded) late=\(SoundPlayer.late) arrived=\(SoundPlayer.arrived) unwanted=\(SoundPlayer.unwanted) starts=\(SoundPlayer.starts) startFails=\(SoundPlayer.startFails) heard=\((0..<34).map { String(e.heard[$0] ?? 0) }.joined(separator: ",")) notPlayed=\(e.notPlayed) trail=\(e.trail) format=\(SoundPlayer.lastFormat) status=\(e.status)") }
            }
        }
        // `--dev-scan`: looks for cameras as the Find screen does and says what it found (no sign-in)
        if args.contains("--dev-scan") {
            setup.scan { say("scan found \(setup.rows.count): " + setup.rows.map { "\($0.device.ip) \($0.device.brand ?? "?") \($0.device.kind)" }.joined(separator: ", ")) }
        }
        // `--dev-ptz-setup <camera name> --dev-ptz-address <ip[:port]> --dev-ptz-login <file>`: attaches turn and zoom to a relayed
        // camera with the login in a JSON file {"user":..,"pass":..}, then says what the camera offers. Nothing is moved.
        if let name = arg("--dev-ptz-setup"), let addr = arg("--dev-ptz-address"), let p = arg("--dev-ptz-login"), let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
           let m = try? JSONDecoder().decode([String: String].self, from: d), let cam = lib.cameras.first(where: { $0.name == name }) {
            DispatchQueue.global(qos: .userInitiated).async {
                let r = lib.setUpPTZ(cam, address: addr, user: m["user"] ?? "", password: m["pass"] ?? "")
                DispatchQueue.main.async {
                    let now = lib.cameras.first { $0.id == cam.id }
                    if let now, let login = lib.ptzLogin(now), let sv = now.ptzService.flatMap({ URL(string: $0) }), let pr = now.ptzProfile, let c = OnvifClient(ip: now.ptzHost ?? now.ip, onvif: now.onvif, login) {
                        DispatchQueue.global().async { let n = c.presets(service: sv, profile: pr).map { $0.name }; say("ptz saved views (the way the pad asks): \(n.count) \(n.prefix(4))") }
                    }
                    say("ptz setup \(name): \(r) · service \(now?.ptzService ?? "-") profile \(now?.ptzProfile ?? "-") login kept \(now.flatMap { lib.ptzLogin($0) } != nil)")
                }
            }
        }
        // `--dev-server <address> --dev-server-login <file>`: connects to a Camdwell server with the login in a JSON file
        // {"pass":.., "id":.., "secret":..} (the last two only for Cloudflare Access), then says what came of it.
        if let addr = arg("--dev-server"), let p = arg("--dev-server-login"), let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
           let m = try? JSONDecoder().decode([String: String].self, from: d) {
            try? FileManager.default.removeItem(atPath: p)
            DispatchQueue.global(qos: .userInitiated).async {
                let r = ServerScreen.connect(ServerAccount(base: ServerLink.tidy(addr), password: m["pass"] ?? "", accessID: m["id"], accessSecret: m["secret"]), lib)
                say("server \(addr): \(r.ok ? "ok" : "failed") · \(r.text) · walls \(DispatchQueue.main.sync { lib.walls })")
            }
        }
        // `--dev-server-prefill <address> --dev-server-login <file>`: saves a server's address and Cloudflare Access service token
        // ({"id":.., "secret":..}) so that only the server's password is left to type under Settings. Nothing is asked of the server.
        if let addr = arg("--dev-server-prefill"), let p = arg("--dev-server-login"), let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
           let m = try? JSONDecoder().decode([String: String].self, from: d) {
            try? FileManager.default.removeItem(atPath: p)
            let ok = ServerLink.shared.save(ServerAccount(base: ServerLink.tidy(addr), password: "", accessID: m["id"], accessSecret: m["secret"]))
            say("server prefill \(addr): saved \(ok) · file removed \(!FileManager.default.fileExists(atPath: p))")
        }
        // `--dev-resolve <name>`: says which addresses this device gets for a name, and how a plain request to it fares
        if let name = arg("--dev-resolve") {
            DispatchQueue.global().async {
                var hints = addrinfo(), res: UnsafeMutablePointer<addrinfo>?
                hints.ai_socktype = SOCK_STREAM
                var found = [String]()
                if getaddrinfo(name, "443", &hints, &res) == 0 {
                    var p = res
                    while let a = p {
                        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(a.pointee.ai_addr, a.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { found.append(String(cString: host)) }
                        p = a.pointee.ai_next
                    }
                    freeaddrinfo(res)
                }
                say("resolve \(name): \(found)")
                let r = ServerLink.shared.call("https://" + name, "/api/state")
                say("request to \(name): status \(r.status) signedIn \(r.json["signedIn"] ?? "-") version \(r.json["version"] ?? "-")")
            }
        }
        // `--dev-capture <folder>`: 12 s after launch takes a snapshot of the enlarged camera and saves 8 s of video,
        // writing both into the folder, and says how each went. Nothing goes to Photos.
        if let dir = arg("--dev-capture") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                guard let p = Players.enlarged?() else { say("capture: no enlarged view"); return }
                p.snapshot { img in
                    let d = img?.jpegData(compressionQuality: 0.9)
                    try? d?.write(to: URL(fileURLWithPath: dir + "/snap.jpg"))
                    say("capture: snapshot \(img.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "none") \(d?.count ?? 0) bytes")
                }
                p.startClip()
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    say("capture: clip running \(p.clipSeconds.map { String(format: "%.1f", $0) } ?? "nil") s")
                    p.stopClip { url in
                        guard let url else { say("capture: no clip"); return }
                        try? FileManager.default.removeItem(atPath: dir + "/clip.mp4")
                        try? FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: dir + "/clip.mp4"))
                        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                        say("capture: clip saved \(size) bytes")
                    }
                }
            }
        }
        // `--dev-server-check`: for each server, asks for six seconds of one camera's sound and for a turning camera's saved
        // views, and says what came back. Nothing is moved and nothing is played.
        if args.contains("--dev-server-check") {
            DispatchQueue.global().async {
                for c in DispatchQueue.main.sync(execute: { lib.cameras.filter { $0.server != nil } }) {
                    guard let base = c.server, let id = c.serverID, let live = c.mainURL, live.contains("a=") else { continue }
                    let kind = live.contains("a=aac") ? "m4a" : "pcm"
                    guard let u = URL(string: "\(base)/audio/\(id).\(kind)") else { continue }
                    final class Count: NSObject, URLSessionDataDelegate {
                        var bytes = 0, status = 0, type = "", first = 0.0
                        let began = Date().timeIntervalSince1970
                        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
                            status = (r as? HTTPURLResponse)?.statusCode ?? 0; type = (r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""; completionHandler(.allow)
                        }
                        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) { if bytes == 0 { first = Date().timeIntervalSince1970 - began }; bytes += d.count }
                    }
                    let k = Count()
                    let s = URLSession(configuration: .default, delegate: k, delegateQueue: nil)
                    s.dataTask(with: ServerLink.shared.request(u)).resume()
                    Thread.sleep(forTimeInterval: 6)
                    s.invalidateAndCancel()
                    say("sound \(c.name) .\(kind): status \(k.status) type \(k.type) bytes \(k.bytes) first after \(String(format: "%.1f", k.first)) s")
                    if kind == "m4a" { break }
                }
                for c in DispatchQueue.main.sync(execute: { lib.cameras.filter { $0.ptzService == "server" } }) {
                    guard let base = c.server, let id = c.serverID else { continue }
                    let r = ServerLink.shared.call(base, "/api/ptz?id=\(id)")
                    say("turn and zoom \(c.name): status \(r.status) saved views \((r.json["presets"] as? [Any])?.count ?? -1) \(r.json["error"] ?? "")")
                }
                say("server check done")
            }
        }
        // `--dev-plus locked|unlocked`: pretends the purchase is on sale and not bought, or bought. `--dev-demo`: adds the
        // demonstration cameras. `--dev-panel plus` is not needed: a locked tile opens the purchase screen.
        // `--dev-intent <seconds>`: as if a purchase had been begun on Camdwell's App Store page that long after the start
        if let t = arg("--dev-intent").flatMap({ Double($0) }) { DispatchQueue.main.asyncAfter(deadline: .now() + t) { Plus.shared.asked = true } }
        if let p = arg("--dev-plus") {
            DispatchQueue.main.async { Plus.pretend = p; Plus.shared.objectWillChange.send() }
        }
        if args.contains("--dev-demo") { lib.addDemo(); say("demo: \(lib.cameras.filter { Library.isDemo($0) }.count) cameras on wall \(lib.wall)") }
        // `--dev-ptz-file <file>`: attaches turn and zoom to several relayed cameras from a JSON list of
        // {"stream": relay stream name, "host":.., "user":.., "pass":..}. Each camera is asked once; the file is deleted afterwards.
        if let p = arg("--dev-ptz-file"), let d = try? Data(contentsOf: URL(fileURLWithPath: p)), let list = try? JSONDecoder().decode([[String: String]].self, from: d) {
            try? FileManager.default.removeItem(atPath: p)
            DispatchQueue.global(qos: .userInitiated).async {
                for e in list {
                    guard let key = e["stream"], let host = e["host"],
                          let cam = DispatchQueue.main.sync(execute: { lib.cameras.first { $0.mainURL?.hasSuffix("/" + key) == true } }) else { continue }
                    let r = lib.setUpPTZ(cam, address: host, user: e["user"] ?? "", password: e["pass"] ?? "")
                    say("ptz \(cam.name) at \(host): \(r)")
                }
                say("ptz done · file removed \(!FileManager.default.fileExists(atPath: p))")
            }
        }
        // `--dev-setup-relay http://host:1984 --dev-net 192.168.1. --dev-only ip,ip`: signs in to the named cameras with the login a
        // go2rtc relay already holds for each address. Logins are read and used here and never printed.
        if let relay = arg("--dev-setup-relay"), let cfg = URL(string: relay + "/api/config").flatMap({ try? String(contentsOf: $0, encoding: .utf8) }) {
            let net = arg("--dev-net") ?? ""
            let only = Set((arg("--dev-only") ?? "").split(separator: ",").map(String.init))
            var logins = [String: Credentials]()
            for raw in cfg.components(separatedBy: .whitespacesAndNewlines) {
                guard let r = raw.range(of: "rtsp://") else { continue }
                let text = String(raw[r.lowerBound...]).components(separatedBy: "#")[0]
                guard let c = URLComponents(string: text), let host = c.host, host.hasPrefix(net), only.contains(host), let u = c.user, !u.isEmpty, logins[host] == nil else { continue }
                logins[host] = Credentials(user: u.removingPercentEncoding ?? u, password: (c.password ?? "").removingPercentEncoding ?? "")
            }
            say("the relay holds logins for \(logins.count) of the named addresses")
            setup.existing = Set(lib.cameras.map { $0.ip }); setup.hinted = lib.hinted
            setup.scan {
                let rows = setup.rows.filter { logins[$0.device.ip] != nil }
                say("scan found \(setup.rows.count) devices, \(rows.count) of them named")
                DispatchQueue.global(qos: .userInitiated).async {
                    var added = 0
                    for r in rows {
                        guard let c = logins[r.device.ip] else { continue }
                        switch CameraLogin.login(r.device, c) {
                        case .ok(let det): DispatchQueue.main.sync { if lib.add(r.device, det, c) { added += det.channels.count } }; say("\(r.device.ip) signed in, \(det.channels.count) picture(s), ptz \(det.ptzService != nil)")
                        case .wrongPassword: say("\(r.device.ip) refused the login")
                        case .noVideo(let why): say("\(r.device.ip) no video: \(why)")
                        case .unreachable: say("\(r.device.ip) did not answer")
                        }
                    }
                    DispatchQueue.main.async { say("\(added) pictures added") }
                }
            }
        }
    }
}
#endif
