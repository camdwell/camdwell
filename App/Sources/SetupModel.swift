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
    private var used = [String: Credentials]()        // the login that worked, per device
    /// Addresses already on the wall: listed, but not signed in to again.
    var existing = Set<String>()
    /// Cameras another device's list named (address, and where each answers ONVIF): asked even when the search misses them.
    var hinted = [String: String?]()

    var connected: Int { rows.filter { if case .ok = $0.state { return true } else { return false } }.count }
    var refused: Int { rows.filter { $0.selected && $0.state == .wrong }.count }
    var waiting: Int { rows.filter { $0.selected && ($0.state == .idle || $0.state == .wrong) }.count }

    func scan(then done: (() -> Void)? = nil) {
        phase = .scanning
        progress = "Looking for cameras on your network…"
        DispatchQueue.global(qos: .userInitiated).async {
            var opt = ScanOptions()
            opt.log = { line in DispatchQueue.main.async { self.progress = line.hasPrefix("Networks") ? "Looking for cameras on your network…" : line } }
            let found = CamDiscovery.scan(opt)
            DispatchQueue.main.async {
                // relays and "possible" devices are listed but not ticked: signing in to them is the user's call
                self.rows = found.map { d in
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
        guard ipValue(ip) != nil, !rows.contains(where: { $0.device.ip == ip }) else { return }
        rows.insert(Row(device: FoundDevice(ip: ip), selected: true, manual: true), at: 0)
        manualIP = ""
        if phase == .welcome { phase = .results }
    }

    /// Tries the typed login on every ticked device that is not connected yet. Each device is tried once per press:
    /// cameras lock an account after a few wrong passwords, so nothing is retried automatically.
    func connect(then done: (() -> Void)? = nil) {
        let c = Credentials(user: user.trimmingCharacters(in: .whitespaces), password: password)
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
            DispatchQueue.main.async { self.phase = .results; done?() }
        }
    }

    /// Puts every connected device on the wall.
    func finish(into lib: Library) -> Int {
        var n = 0, failed = 0
        for i in rows.indices {
            let r = rows[i]
            guard case .ok = r.state, let det = r.details, let c = used[r.device.ip] else { continue }
            // marked as on the wall, so closing the window afterwards does not add it a second time
            if lib.add(r.device, det, c) { n += det.channels.count; rows[i].state = .have } else { failed += 1 }
        }
        note = failed == 0 ? "" : SetupModel.keychainNote(failed)
        return n
    }

    static func keychainNote(_ failed: Int) -> String {
        #if os(iOS)
        return "\(failed) could not be added because the login could not be saved on this device. Unlock it and try again."
        #else
        return "\(failed) could not be added because your Mac's Keychain would not store the login. Open Keychain Access, unlock the login keychain, and try again."
        #endif
    }
}
