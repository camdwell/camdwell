import SwiftUI
import CamKit

/// Finding cameras and signing in to them: the first thing a new user does.
final class SetupModel: ObservableObject {
    enum Phase { case welcome, scanning, results, connecting }
    enum Status: Equatable {
        case idle, trying, ok(Int), wrong, noVideo(String), unreachable, have
    }
    struct Row: Identifiable {
        var id: String { device.ip }
        var device: FoundDevice
        var selected: Bool
        /// Typed in by the user, who therefore vouches for it: an unscrambled login is allowed for it.
        var manual = false
        var state = Status.idle
        var details: CameraDetails?
    }

    @Published var phase = Phase.welcome
    @Published var progress = ""
    @Published var rows: [Row] = []
    @Published var user = "admin"
    @Published var password = ""
    @Published var manualIP = ""
    /// Something that went wrong and the user must know about.
    @Published var note = ""
    /// The login (user name and password together) that some cameras refused last time. The sign-in button stays
    /// off until either has changed: the same wrong login sent again only counts towards the cameras' lock-out.
    @Published var refusedLogin: String?
    var loginKey: String { user.trimmingCharacters(in: .whitespaces) + "\n" + password }
    var repeatsRefusal: Bool { refusedLogin == loginKey }
    private var used = [String: Credentials]()        // the login that worked, per device
    /// Addresses already on the wall: listed, but not signed in to again.
    var existing = Set<String>()
    /// Cameras another device's list named (address, and where each answers ONVIF): asked even when the search misses them.
    var hinted = [String: String?]()
    /// What the user chose before adding: the pictures wanted of each device (all when it has no entry), names typed
    /// for them, and the wall they go on.
    @Published var picks = [String: Set<Int>]()
    @Published var names = [String: [Int: String]]()
    @Published var wall = "Home"

    func wanted(_ ip: String, _ i: Int) -> Bool { picks[ip]?.contains(i) ?? true }
    func want(_ ip: String, _ i: Int, _ on: Bool) {
        guard let n = rows.first(where: { $0.device.ip == ip })?.details?.channels.count else { return }
        var set = picks[ip] ?? Set(0..<n)
        if on { set.insert(i) } else { set.remove(i) }
        picks[ip] = set
    }
    /// Pictures of every signed-in device, and how many of them are still wanted.
    var pictures: Int { rows.reduce(0) { if case .ok(let n) = $1.state { return $0 + n } else { return $0 } } }
    var chosen: Int { rows.reduce(0) { t, r in if case .ok(let n) = r.state { return t + (picks[r.device.ip]?.count ?? n) } else { return t } } }

    /// Brings the list into step with the walls when the screen is opened again: a camera removed since can be
    /// signed in to again, and one added since is marked as there.
    func settle() {
        for i in rows.indices {
            let have = existing.contains(rows[i].device.ip)
            if rows[i].state == .have, !have { rows[i].state = .idle; rows[i].selected = rows[i].device.kind != .possible }
            else if rows[i].state == .idle, have { rows[i].state = .have; rows[i].selected = false }
        }
    }

    var connected: Int { rows.filter { if case .ok = $0.state { return true } else { return false } }.count }
    var refused: Int { rows.filter { $0.selected && $0.state == .wrong }.count }
    var waiting: Int { rows.filter { $0.selected && ($0.state == .idle || $0.state == .wrong || $0.state == .unreachable) }.count }

    func scan(then done: (() -> Void)? = nil) {
        phase = .scanning
        refusedLogin = nil
        progress = "Looking for cameras on your network…"
        DispatchQueue.global(qos: .userInitiated).async {
            var opt = ScanOptions()
            opt.log = { line in DispatchQueue.main.async { self.progress = SetupModel.plain(line) } }
            let found = CamDiscovery.scan(opt)
            DispatchQueue.main.async {
                // relays and "possible" devices are listed but not ticked: signing in to them is the user's call
                // cameras that signed in but are not on a wall yet stay as they are, with their details
                let kept = self.rows.filter { if case .ok = $0.state, $0.details != nil { return true } else { return false } }
                let keptIPs = Set(kept.map { $0.device.ip })
                self.rows = kept + found.filter { !keptIPs.contains($0.ip) }.map { d in
                    let have = self.existing.contains(d.ip)
                    return Row(device: d, selected: !have && d.kind != .possible && d.brand != "go2rtc", state: have ? .have : .idle)
                }
                for (ip, onvif) in self.hinted where !self.existing.contains(ip) {
                    if let i = self.rows.firstIndex(where: { $0.device.ip == ip }) {
                        if self.rows[i].device.onvif == nil { self.rows[i].device.onvif = onvif }
                        self.rows[i].selected = true
                    } else {
                        var d = FoundDevice(ip: ip); d.onvif = onvif
                        self.rows.insert(Row(device: d, selected: true), at: 0)
                    }
                }
                self.phase = .results
                done?()
            }
        }
    }

    func addManual() {
        let ip = manualIP.trimmingCharacters(in: .whitespaces)
        guard ipValue(ip) != nil else { return }
        if rows.contains(where: { $0.device.ip == ip }) { note = "That address is already in the list."; return }
        note = ""; refusedLogin = nil
        rows.insert(Row(device: FoundDevice(ip: ip), selected: true, manual: true), at: 0)
        manualIP = ""
        if phase == .welcome { phase = .results }
    }

    /// Tries the typed login on every ticked device that is not connected yet. Each device is tried once per press:
    /// cameras lock an account after a few wrong passwords, so nothing is retried automatically.
    func connect(then done: (() -> Void)? = nil) {
        let c = Credentials(user: user.trimmingCharacters(in: .whitespaces), password: password)
        let loginKey = self.loginKey
        let todo = rows.indices.filter { rows[$0].selected && (rows[$0].state == .idle || rows[$0].state == .wrong || rows[$0].state == .unreachable) }
        guard !todo.isEmpty, !c.user.isEmpty else { done?(); return }
        phase = .connecting
        for i in todo { rows[i].state = .trying }
        let devices = todo.map { rows[$0].device }
        let manual = Set(todo.filter { rows[$0].manual }.map { rows[$0].device.ip })
        DispatchQueue.global(qos: .userInitiated).async {
            let lock = NSLock()
            var results = [String: (Status, CameraDetails?)]()
            DispatchQueue.concurrentPerform(iterations: devices.count) { k in
                let d = devices[k]
                var out: (Status, CameraDetails?)
                var c = c
                c.allowPlain = manual.contains(d.ip)
                switch CameraLogin.login(d, c) {
                case .ok(let det): out = (.ok(det.channels.count), det)
                case .wrongPassword: out = (.wrong, nil)
                case .noVideo(let why): out = (.noVideo(why), nil)
                case .unreachable: out = (.unreachable, nil)
                }
                lock.lock(); results[d.ip] = out; lock.unlock()
                DispatchQueue.main.async {
                    if let i = self.rows.firstIndex(where: { $0.device.ip == d.ip }) {
                        self.rows[i].state = out.0; self.rows[i].details = out.1
                        if out.1 != nil { self.used[d.ip] = c }       // with the per-device setting it was made with
                    }
                }
            }
            lock.lock(); let anyRefused = results.values.contains(where: { $0.0 == .wrong }); lock.unlock()
            DispatchQueue.main.async {
                self.phase = .results
                if anyRefused { self.refusedLogin = loginKey }
                done?()
            }
        }
    }

    /// Puts every connected device on the wall.
    func finish(into lib: Library) -> Int {
        var n = 0, failed = 0
        for i in rows.indices {
            let r = rows[i]
            guard case .ok = r.state, let det = r.details, let c = used[r.device.ip] else { continue }
            // marked as on the wall, so closing the window afterwards does not add it a second time
            let only = picks[r.device.ip]
            if only?.isEmpty == true { continue }             // every picture of it was switched off: it stays signed in, and is not added
            let w = wall.trimmingCharacters(in: .whitespaces)
            if lib.add(r.device, det, c, only: only, names: names[r.device.ip] ?? [:], wall: w.isEmpty ? nil : w) {
                n += only?.count ?? det.channels.count; rows[i].state = .have
                picks[r.device.ip] = nil; names[r.device.ip] = nil
            } else { failed += 1 }
        }
        note = failed == 0 ? "" : SetupModel.keychainNote(failed)
        return n
    }

    /// What the search says while it runs, in words that fit the device it runs on.
    static func plain(_ line: String) -> String {
        if line.hasPrefix("Networks") { return "Looking for cameras on your network…" }
        #if os(iOS)
        if line.contains("not on a local network") { return "This device is not on Wi-Fi or another local network." }
        if line.contains("is a large network") { return "This is a large network: looking at the part nearest this device." }
        #endif
        return line
    }

    static func keychainNote(_ failed: Int) -> String {
        #if os(iOS)
        return "\(failed) could not be added because the login could not be saved on this device. Unlock it and try again."
        #else
        return "\(failed) could not be added because your Mac's Keychain would not store the login. Open Keychain Access, unlock the login keychain, and try again."
        #endif
    }
}
