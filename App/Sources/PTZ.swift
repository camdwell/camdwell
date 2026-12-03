import SwiftUI
import CamKit

/// Turning and zooming one camera. Commands go straight to the camera; nothing is sent twice for the same move.
final class PTZController: ObservableObject {
    @Published var presets: [OnvifClient.Preset] = []
    @Published var note = ""
    private let q = DispatchQueue(label: "ptz")
    private var client: OnvifClient?
    private var service: URL?
    private var profile = ""
    private var moving = false
    private var last = (0.0, 0.0, 0.0)
    private var observer: NSObjectProtocol?
    #if os(iOS)
    private static let resigned = UIApplication.willResignActiveNotification
    #else
    private static let resigned = NSApplication.didResignActiveNotification
    #endif

    /// Set for a camera watched through a Camdwell server: the commands go to the server, which passes them on.
    private var remote: (base: String, id: String)?

    /// `twin` is the same camera as a connected Camdwell server offers it. When the camera's own address cannot be
    /// reached from where this device is (away from its network), commands go through the server instead.
    func attach(_ cam: SavedCamera, _ login: Credentials?, twin: SavedCamera? = nil) {
        if cam.server == nil, let twin, twin.ptzService == "server", let u = cam.ptzService.flatMap({ URL(string: $0) }), let host = u.host {
            let port = UInt16(u.port ?? 80)
            q.async { [weak self] in
                let direct = StreamRelay.webAnswers(host: host, port: port)
                DispatchQueue.main.async { self?.attach(direct ? cam : twin, direct ? login : nil) }
            }
            return
        }
        if let base = cam.server, let id = cam.serverID {
            guard cam.ptzService == "server" else { return }
            remote = (base, id)
            q.async { [weak self] in
                let r = ServerLink.shared.call(base, "/api/ptz?id=\(id)")
                let list = (r.json["presets"]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { try? JSONDecoder().decode([OnvifClient.Preset].self, from: $0) } ?? []
                DispatchQueue.main.async { self?.presets = list }
            }
            observer = NotificationCenter.default.addObserver(forName: PTZController.resigned, object: nil, queue: .main) { [weak self] _ in self?.stop() }
            return
        }
        guard let login, let s = cam.ptzService.flatMap({ URL(string: $0) }), let p = cam.ptzProfile else { return }
        client = OnvifClient(ip: cam.ptzHost ?? cam.ip, onvif: cam.onvif, login)
        service = s; profile = p
        q.async { [weak self] in
            guard let self, let c = self.client else { return }
            let list = c.presets(service: s, profile: p)
            DispatchQueue.main.async { self.presets = list }
        }
        // a button still held when the app loses focus never reports its release: stop the camera
        observer = NotificationCenter.default.addObserver(forName: PTZController.resigned, object: nil, queue: .main) { [weak self] _ in self?.stop() }
    }

    private func tell(_ r: (base: String, id: String), _ body: [String: Any], failing: String) {
        var b = body; b["id"] = r.id
        q.async { [weak self] in
            let ok = ServerLink.shared.call(r.base, "/api/ptz", method: "POST", body: b).status == 200
            if !failing.isEmpty { DispatchQueue.main.async { self?.note = ok ? "" : failing } }
        }
    }

    func move(pan: Double, tilt: Double, zoom: Double) {
        if let r = remote {
            guard !(moving && last == (pan, tilt, zoom)) else { return }
            moving = true; last = (pan, tilt, zoom)
            tell(r, ["pan": pan, "tilt": tilt, "zoom": zoom], failing: "The camera did not accept the move.")
            return
        }
        guard let c = client, let s = service, !(moving && last == (pan, tilt, zoom)) else { return }
        moving = true; last = (pan, tilt, zoom)
        let p = profile
        q.async { [weak self] in
            let ok = c.move(service: s, profile: p, pan: pan, tilt: tilt, zoom: zoom)
            DispatchQueue.main.async { self?.note = ok ? "" : "The camera did not accept the move." }
        }
    }

    /// Sends a Stop and, if the camera does not take it (an answer that fails, or none in time), sends it again, up to three
    /// times: a camera left turning is worse than one that stops late. Says so if it never confirmed.
    private func stopConfirmed(_ once: @escaping () -> Bool) {
        q.async { [weak self] in
            var ok = false
            for _ in 0..<3 { if once() { ok = true; break } }
            DispatchQueue.main.async {
                if !ok { self?.note = "The camera did not confirm that it stopped. Press a direction and let go again, or check the camera." }
                else if self?.note.hasPrefix("The camera did not confirm") == true { self?.note = "" }
            }
        }
    }

    func stop() {
        if let r = remote {
            if moving { moving = false; stopConfirmed { ServerLink.shared.call(r.base, "/api/ptz", method: "POST", body: ["id": r.id, "stop": true]).status == 200 } }
            return
        }
        guard moving, let c = client, let s = service else { return }
        moving = false
        let p = profile
        stopConfirmed { c.stop(service: s, profile: p) }
    }

    func go(_ preset: OnvifClient.Preset) {
        if let r = remote { tell(r, ["preset": preset.id], failing: "The camera did not go to that view."); return }
        guard let c = client, let s = service else { return }
        let p = profile
        q.async { [weak self] in
            let ok = c.goto(service: s, profile: p, preset: preset.id)
            DispatchQueue.main.async { self?.note = ok ? "" : "The camera did not go to that view." }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if moving, let r = remote { let id = r.id, base = r.base; q.async { _ = ServerLink.shared.call(base, "/api/ptz", method: "POST", body: ["id": id, "stop": true]) } }
        if moving, let c = client, let s = service { let p = profile; q.async { c.stop(service: s, profile: p) } }
    }
}

#if os(macOS)
/// On-screen controls for a camera that can turn and zoom. Hold a button to move; let go to stop.
struct PTZPad: View {
    @EnvironmentObject var lib: Library
    let cam: SavedCamera
    @StateObject private var ptz = PTZController()

    private func hold(_ pan: Double, _ tilt: Double, _ zoom: Double, _ icon: String, _ hint: String) -> some View {
        Image(systemName: icon).font(.system(size: 16, weight: .bold)).frame(width: 40, height: 40)
            .background(.white.opacity(0.12), in: .rect(cornerRadius: 9)).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in ptz.move(pan: pan, tilt: tilt, zoom: zoom) }.onEnded { _ in ptz.stop() })
            .help(hint)
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 4) {
                hold(0, 0.5, 0, "chevron.up", "Hold to tilt up")
                HStack(spacing: 4) {
                    hold(-0.5, 0, 0, "chevron.left", "Hold to turn left")
                    Image(systemName: "dot.scope").frame(width: 40, height: 40).foregroundStyle(.secondary)
                    hold(0.5, 0, 0, "chevron.right", "Hold to turn right")
                }
                hold(0, -0.5, 0, "chevron.down", "Hold to tilt down")
            }
            VStack(spacing: 4) {
                hold(0, 0, 0.5, "plus.magnifyingglass", "Hold to zoom in")
                hold(0, 0, -0.5, "minus.magnifyingglass", "Hold to zoom out")
            }
            if !ptz.presets.isEmpty {
                Menu {
                    ForEach(ptz.presets) { p in Button(p.name) { ptz.go(p) } }
                } label: { Label("Saved Views", systemImage: "scope") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            if !ptz.note.isEmpty { Text(ptz.note).font(.caption).foregroundStyle(.orange) }
        }
        .padding(12)
        .background(.black.opacity(0.55), in: .rect(cornerRadius: 14))
        .foregroundStyle(.white)
        .onAppear { ptz.attach(cam, lib.ptzLogin(cam), twin: lib.serverTwin(of: cam)) }
        .onDisappear { ptz.stop() }
    }
}
#endif


/// Attaches turn and zoom to a camera that is shown through a relay or a recorder, by asking the camera itself once.
struct PTZSetupForm: View {
    @EnvironmentObject var lib: Library
    let cam: SavedCamera
    var done: () -> Void
    @State private var address = ""
    @State private var user = "admin"
    @State private var password = ""
    @State private var checking = false
    @State private var outcome = ""
    @State private var good = false
    @State private var confirmRemove = false
    /// The address and login that the camera refused: the button stays off until one of them changes.
    @State private var refusedWith: String?
    private var loginKey: String { address.trimmingCharacters(in: .whitespaces) + "\n" + user.trimmingCharacters(in: .whitespaces) + "\n" + password }

    private var current: SavedCamera { lib.cameras.first { $0.id == cam.id } ?? cam }

    var body: some View {
        #if os(iOS)
        NavigationStack {
            form.navigationTitle("Turn and Zoom").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(good ? "Done" : "Cancel") { done() } } }
        }
        #else
        form
        #endif
    }

    private var form: some View {
        Form {
            Section {
                TextField("Camera address, e.g. 192.168.1.50", text: $address).autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never).keyboardType(.numbersAndPunctuation)
                #endif
                TextField("User name", text: $user).autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
                SecureField("Password", text: $password)
            } header: { Text("Turn and zoom for \(cam.name)") } footer: {
                Text("This picture comes through a relay or a recorder, which cannot pass on turn-and-zoom commands. Type the camera's own address and login: Camdwell asks the camera once, and keeps the login in the Keychain. This device must be able to reach that address.")
            }
            Section {
                Button { save() } label: { HStack { Text(checking ? "Asking the camera…" : "Check and Save"); if checking { Spacer(); ProgressView().controlSize(.small) } } }
                    .disabled(checking || password.isEmpty || address.trimmingCharacters(in: .whitespaces).isEmpty || user.trimmingCharacters(in: .whitespaces).isEmpty || refusedWith == loginKey)
                if !outcome.isEmpty { Label(outcome, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(good ? .green : .orange) }
                if current.ptzHost != nil {
                    Button("Remove Turn and Zoom from This Camera", role: .destructive) { confirmRemove = true }
                        .confirmationDialog("Remove turn and zoom from this camera?", isPresented: $confirmRemove, titleVisibility: .visible) {
                            Button("Remove", role: .destructive) { lib.removePTZ(cam); outcome = "Removed."; good = true }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("The camera itself is not changed. Its login is removed from this device.") }
                }
                #if !os(iOS)
                Button(good ? "Done" : "Cancel") { done() }
                #endif
            }
        }
        .onAppear { if let h = current.ptzHost { address = h } }
    }

    private func save() {
        let a = address, u = user.trimmingCharacters(in: .whitespaces), p = password, key = loginKey
        checking = true; outcome = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let r = lib.setUpPTZ(cam, address: a, user: u, password: p)
            DispatchQueue.main.async {
                checking = false; good = false
                switch r {
                case .ok: good = true; outcome = "The camera accepted it. Open the camera large to turn and zoom it."
                case .refused: refusedWith = key; outcome = "The camera refused that login. Nothing was saved. Change the address, user name or password before trying again: cameras lock after a few wrong passwords."
                case .cannotMove(let why): outcome = why
                case .unreachable: outcome = "No camera answered at that address from the network this device is on."
                case .notSaved: outcome = "The login could not be saved on this device."
                }
            }
        }
    }
}
