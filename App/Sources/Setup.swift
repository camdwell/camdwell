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
        for r in rows {
            guard let det = r.details, let c = used[r.device.ip] else { continue }
            if lib.add(r.device, det, c) { n += det.channels.count } else { failed += 1 }
        }
        note = failed == 0 ? "" : "\(failed) could not be added because your Mac's Keychain would not store the login. Open Keychain Access, unlock the login keychain, and try again."
        return n
    }
}

struct SetupView: View {
    @EnvironmentObject var lib: Library
    @ObservedObject var model: SetupModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            switch model.phase {
            case .welcome: welcome.onAppear { model.existing = Set(lib.cameras.map { $0.ip }) }
            case .scanning: scanning
            case .results, .connecting: results
            }
        }
        .frame(minWidth: 720, minHeight: 520)
        .navigationTitle(lib.cameras.isEmpty ? "Homestead" : "Add Cameras")
    }

    var welcome: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "video.fill").font(.system(size: 54)).foregroundStyle(.tint)
            Text(lib.cameras.isEmpty ? "Welcome to Homestead" : "Add more cameras").font(.largeTitle.weight(.semibold))
            Text(lib.cameras.isEmpty ? "Homestead finds the cameras on your network and shows them all on one screen. Your video stays on your network."
                 : "Homestead looks at your network again. Cameras you already have stay as they are.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            Button { model.scan() } label: { Text(lib.cameras.isEmpty ? "Find my cameras" : "Look for cameras").frame(minWidth: 180) }
                .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            if lib.cameras.isEmpty {
                Text("macOS will ask to let Homestead find devices on your local network. Choose Allow, or it cannot see your cameras.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            }
            Spacer()
            if !lib.cameras.isEmpty { Button("Cancel") { close() } }
        }
        .padding(30)
    }

    var scanning: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView().controlSize(.large)
            Text(model.progress).font(.title3)
            Text("This usually takes ten to twenty seconds.").foregroundStyle(.secondary)
            Spacer()
        }
        .padding(30)
    }

    func icon(_ d: FoundDevice) -> String { d.kind == .recorder ? "externaldrive.fill" : d.kind == .possible ? "questionmark.circle" : "video.fill" }

    func stateView(_ r: SetupModel.Row) -> some View {
        Group {
            switch r.state {
            case .idle: Text(r.device.kind == .possible ? "might be a camera" : "found").foregroundStyle(.secondary)
            case .trying: HStack(spacing: 6) { ProgressView().controlSize(.small); Text("signing in…") }
            case .ok(let n): Label(n == 1 ? "connected" : "connected · \(n) pictures", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .wrong: Label("wrong username or password", systemImage: "lock.fill").foregroundStyle(.orange)
            case .noVideo(let why): Label("no video found", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(why)
            case .unreachable: Label("did not answer", systemImage: "wifi.slash").foregroundStyle(.orange)
            case .have: Text("already in Homestead").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    var results: some View {
        VStack(alignment: .leading, spacing: 14) {
            let cams = model.rows.filter { $0.device.kind != .possible }.count
            Text(model.rows.isEmpty ? "No cameras found" : "Found \(cams) \(cams == 1 ? "camera" : "cameras and recorders")").font(.title2.weight(.semibold))
            if model.rows.isEmpty {
                Text("Check that this Mac is on the same network as the cameras, and that you chose Allow when macOS asked about your local network (System Settings → Privacy & Security → Local Network). You can also add a camera by its address below.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Type the username and password you use for your cameras (leave the password empty if they have none). Homestead tries it once on each ticked device and keeps it in your Mac's Keychain.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.rows.count > 3 {
                HStack(spacing: 12) {
                    Button("Tick all") { for i in model.rows.indices where model.rows[i].state == .idle || model.rows[i].state == .wrong { model.rows[i].selected = true } }
                    Button("Untick all") { for i in model.rows.indices where model.rows[i].state == .idle || model.rows[i].state == .wrong { model.rows[i].selected = false } }
                    Text("\(model.rows.filter { $0.selected && $0.state != .have }.count) ticked").foregroundStyle(.secondary)
                    Spacer()
                }
                .buttonStyle(.link).font(.callout)
            }
            List {
                ForEach($model.rows) { $r in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $r.selected).labelsHidden().disabled({ if case .ok = r.state { return true }; return r.state == .have }())
                        Image(systemName: icon(r.device)).frame(width: 22).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text([r.device.brand, r.device.model].compactMap { $0 }.joined(separator: " ").isEmpty ? (r.device.kind == .recorder ? "Recorder" : "Camera")
                                 : [r.device.brand, r.device.model].compactMap { $0 }.joined(separator: " ")).lineLimit(1)
                            Text(r.device.ip).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Spacer()
                        stateView(r)
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .frame(minHeight: 200)
            HStack(spacing: 10) {
                TextField("Username", text: $model.user).frame(width: 150)
                SecureField("Password", text: $model.password).frame(width: 190).onSubmit { model.connect() }
                Button(model.refused > 0 ? "Try on the ones that refused" : "Sign in") { model.connect() }
                    .disabled(model.phase == .connecting || model.user.trimmingCharacters(in: .whitespaces).isEmpty || model.waiting == 0)
                    .keyboardShortcut(model.connected == 0 ? .defaultAction : nil)
                if model.phase == .connecting { ProgressView().controlSize(.small) }
                Spacer()
            }
            .textFieldStyle(.roundedBorder)
            if model.refused > 0 {
                Text("\(model.refused) refused that login. If some cameras have a different password, type it and press the button again: only the ones that refused are tried.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !model.note.isEmpty { Label(model.note, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 10) {
                TextField("Add a camera by address, e.g. 192.168.1.50", text: $model.manualIP).frame(width: 300).textFieldStyle(.roundedBorder).onSubmit { model.addManual() }
                Button("Add") { model.addManual() }.disabled(ipValue(model.manualIP.trimmingCharacters(in: .whitespaces)) == nil)
                Button("Look again") { model.scan() }.disabled(model.phase == .connecting)
                Spacer()
                if !lib.cameras.isEmpty || model.connected > 0 { Button("Cancel") { close() } }
                Button(model.connected == 0 ? "Show my cameras" : "Show my \(model.connected == 1 ? "camera" : "\(model.connected) cameras")") {
                    if model.finish(into: lib) > 0 || model.note.isEmpty { close() }
                }
                .buttonStyle(.borderedProminent).disabled(model.connected == 0 || model.phase == .connecting)
                .keyboardShortcut(model.connected > 0 ? .defaultAction : nil)
            }
        }
        .padding(24)
    }
}
