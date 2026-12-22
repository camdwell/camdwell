import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CamKit

// MARK: finding cameras

struct FindScreen: View {
    @EnvironmentObject var lib: Library
    @ObservedObject var model: SetupModel
    @Environment(\.dismiss) private var dismiss
    @State private var reviewing = false
    @ObservedObject private var plus = Plus.shared

    /// Why the sign-in button cannot be pressed yet, so it is not left to be guessed.
    private var whyNot: String {
        if model.phase == .connecting { return "" }
        if model.waiting == 0 { return model.rows.isEmpty ? "" : " Switch on at least one camera below to sign in to it." }
        return model.password.isEmpty ? " Type the password to sign in." : ""
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .welcome, .scanning:
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.large)
                        Text(model.progress.isEmpty ? "Looking for cameras on your network…" : model.progress).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Text("This takes about half a minute.").font(.footnote).foregroundStyle(.secondary)
                    }.padding(30)
                case .results, .connecting: results
                }
            }
            .navigationTitle("Find Cameras").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if model.connected > 0 {
                        Button(model.pictures == 1 ? "Add 1 Camera" : "Add \(model.pictures) Cameras") { reviewing = true }.fontWeight(.semibold)
                    }
                }
            }
            .navigationDestination(isPresented: $reviewing) { ReviewScreen(model: model) { dismiss() } }
        }
        // cameras that signed in go onto the wall however this screen is closed; the typed password is not kept
        .onDisappear { if model.connected > 0 { _ = model.finish(into: lib) }; model.password = "" }
        .onAppear {
            model.existing = Set(lib.cameras.map { $0.ip })
            model.hinted = lib.hinted
            model.settle()
            if model.phase == .welcome || (model.rows.isEmpty && model.phase != .scanning) { model.scan() }
        }
    }

    private var results: some View {
        Form {
            if !model.note.isEmpty { Section { Label(model.note, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
            Section {
                TextField("User name", text: $model.user).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username).accessibilityLabel("User name")
                SecureField("Password", text: $model.password).textContentType(.password).accessibilityLabel("Password")
                Button { model.connect() } label: {
                    HStack { Text(model.phase == .connecting ? "Signing in…" : "Sign In to the Selected Cameras"); if model.phase == .connecting { Spacer(); ProgressView() } }
                }
                .disabled(model.phase == .connecting || model.password.isEmpty || model.waiting == 0 || model.repeatsRefusal)
            } header: { Text("The cameras' login") } footer: {
                Text(model.refused > 0 ? "\(model.refused) refused that login. Cameras lock after a few wrong passwords, so the button stays off until you change the user name or password. Then only those that refused are asked."
                     : "The user name and password you use for the cameras themselves. Each camera is asked at most twice per press." + whyNot)
            }
            if !plus.open, lib.cameras.count + model.rows.filter({ $0.state != .have }).count > Plus.freeCameras {
                Section { Label("Camdwell shows \(Plus.freeCameras) cameras for free. More can be added now; they are shown once Camdwell Plus is unlocked.", systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                if model.rows.isEmpty { Text("No cameras were found. Check that this device is on the same Wi-Fi as the cameras and that Camdwell is allowed to find devices on your local network (Settings, Privacy & Security, Local Network).").foregroundStyle(.secondary)
                    Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                }
                ForEach($model.rows) { $row in
                    Toggle(isOn: $row.selected) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(FindScreen.title(row.device)).lineLimit(2)
                            Text(row.device.ip + " · " + FindScreen.state(row)).font(.caption).foregroundStyle(FindScreen.colour(row.state)).lineLimit(2)
                        }
                    }
                    .disabled(row.state == .have || row.state == .trying || { if case .ok = row.state { return true } else { return false } }())
                }
            } header: { Text(model.rows.isEmpty ? "Found" : "Found \(model.rows.count)") }
            Section {
                HStack {
                    TextField("192.168.1.50", text: $model.manualIP).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().accessibilityLabel("Camera address")
                    Button("Add") { model.addManual() }.disabled(ipValue(model.manualIP.trimmingCharacters(in: .whitespaces)) == nil)
                }
                Button("Look Again") { model.scan() }.disabled(model.phase == .connecting)
            } header: { Text("A camera that was not found") } footer: { Text("Type its address. Its login may then be sent unencrypted if the camera accepts nothing else.") }
        }
    }

    static func title(_ d: FoundDevice) -> String {
        let what = [d.brand, d.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return what.isEmpty ? (d.brand == "go2rtc" ? "Relay" : d.kind == .recorder ? "Recorder" : "Camera") : what
    }
    static func state(_ r: SetupModel.Row) -> String {
        switch r.state {
        case .idle: return r.device.kind == .possible ? "May be a camera" : (r.device.kind == .recorder ? "A recorder: every camera on it is added" : "Ready to sign in")
        case .trying: return "Signing in…"
        case .ok(let n): return n == 1 ? "Signed in" : "Signed in · \(n) pictures"
        case .wrong: return "Refused that login"
        case .noVideo(let why): return "Signed in, but no video: \(why)"
        case .unreachable: return "Did not answer"
        case .have: return "Already on your walls"
        }
    }
    static func colour(_ s: SetupModel.Status) -> Color {
        switch s { case .ok: return .green; case .wrong, .noVideo, .unreachable: return .orange; default: return .secondary }
    }
}

/// Before the cameras that signed in go on a wall: which pictures, under what names, on which wall.
struct ReviewScreen: View {
    @EnvironmentObject var lib: Library
    @ObservedObject var model: SetupModel
    let done: () -> Void

    private var ready: [SetupModel.Row] { model.rows.filter { if case .ok = $0.state { return $0.details != nil } else { return false } } }

    var body: some View {
        Form {
            Section {
                WallField(wall: $model.wall)
            } header: { Text("Wall") } footer: { Text("The wall the new cameras go on. Leave it as Home, pick another, or type a new name.") }
            ForEach(ready) { row in
                let n = row.details?.channels.count ?? 0
                Section {
                    ForEach(0..<n, id: \.self) { i in
                        HStack {
                            Toggle("", isOn: Binding(get: { model.wanted(row.device.ip, i) }, set: { model.want(row.device.ip, i, $0) })).labelsHidden()
                                .accessibilityLabel("Add picture \(i + 1)")
                            TextField(lib.proposedName(row.device, row.details!, picture: i), text: Binding(get: { model.names[row.device.ip]?[i] ?? "" }, set: { model.names[row.device.ip, default: [:]][i] = $0 }))
                                .disabled(!model.wanted(row.device.ip, i)).accessibilityLabel("Name of picture \(i + 1)")
                        }
                    }
                } header: { Text(FindScreen.title(row.device) + " · " + row.device.ip) } footer: {
                    if n > 1 { Text("Switch off the pictures you do not want. A name can be typed over the one suggested.") }
                }
            }
            if !model.note.isEmpty { Section { Label(model.note, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
        }
        .navigationTitle("Add to Camdwell").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") { _ = model.finish(into: lib); if model.note.isEmpty { done() } }.fontWeight(.semibold).disabled(model.chosen == 0)
            }
        }
    }
}

/// A wall's name: typed, or picked from the walls there already are.
struct WallField: View {
    @EnvironmentObject var lib: Library
    @Binding var wall: String
    var body: some View {
        HStack {
            TextField("Home", text: $wall).accessibilityLabel("Wall name")
            Menu {
                ForEach(lib.walls.contains("Home") ? lib.walls : ["Home"] + lib.walls, id: \.self) { w in Button(w) { wall = w } }
            } label: { Image(systemName: "chevron.up.chevron.down").frame(width: 44, height: 44) }
            .accessibilityLabel("Choose a wall")
        }
    }
}

/// Types a camera's login again (its password was changed, or it was never saved here) without losing its name or place.
struct ChangeLoginForm: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    let cam: SavedCamera
    @State private var user = "admin"
    @State private var password = ""
    @State private var checking = false
    @State private var outcome = ""
    @State private var good = false
    /// The login the camera refused: the button stays off until the user name or password changes.
    @State private var refusedWith: String?
    private var loginKey: String { user.trimmingCharacters(in: .whitespaces) + "\n" + password }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("User name", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username).accessibilityLabel("User name")
                    SecureField("Password", text: $password).textContentType(.password).accessibilityLabel("Password")
                } header: { Text("Login for \(cam.name)") } footer: {
                    Text("The login of the camera or recorder at \(cam.ip). Camdwell asks it at most twice; cameras lock after a few wrong passwords, so check it before trying again.")
                }
                Section {
                    Button { save() } label: { HStack { Text(checking ? "Asking the camera…" : "Check and Save"); if checking { Spacer(); ProgressView() } } }
                        .disabled(checking || password.isEmpty || user.trimmingCharacters(in: .whitespaces).isEmpty || refusedWith == loginKey)
                    if !outcome.isEmpty { Label(outcome, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(good ? .green : .orange) }
                }
            }
            .navigationTitle("Change Login").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(good ? "Done" : "Cancel") { dismiss() } } }
            .onAppear { if let c = lib.login(cam), !c.user.isEmpty { user = c.user } }
        }
    }

    private func save() {
        var d = FoundDevice(ip: cam.ip, brand: cam.maker, onvif: cam.onvif)
        d.mac = cam.mac; d.model = cam.model
        var c = Credentials(user: user.trimmingCharacters(in: .whitespaces), password: password)
        c.allowPlain = lib.login(cam)?.allowPlain ?? false
        // only the pictures already on the walls come back: ones left out when the device was added stay out
        let mine = Set(lib.cameras.filter { $0.ip == cam.ip }.map { $0.picture })
        let key = loginKey
        checking = true; outcome = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let r = CameraLogin.login(d, c)
            DispatchQueue.main.async {
                checking = false; good = false
                switch r {
                case .ok(let det):
                    good = lib.add(d, det, c, only: mine)
                    outcome = good ? "The camera accepted it. Saved." : "It could not be saved on this device."
                    if good { Haptic.success() }
                case .wrongPassword: refusedWith = key; outcome = "The camera refused that login. Nothing was changed. Change the user name or password before trying again."
                case .noVideo(let why): outcome = "It signed in, but gave no video: \(why)"
                case .unreachable: outcome = "The camera did not answer from the network this device is on."
                }
            }
        }
    }
}

// MARK: a stream by its address

struct AddStreamScreen: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var main = "rtsp://"
    @State private var sub = ""
    @State private var wall = "Home"
    @State private var testing = false
    @State private var tested = ""
    @State private var testedGood = false

    /// Why Add and Test cannot be pressed yet, in words; nil when they can.
    private var why: String? {
        let m = main.trimmingCharacters(in: .whitespaces), s = sub.trimmingCharacters(in: .whitespaces)
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the camera a name to add it." }
        if !m.lowercased().hasPrefix("rtsp://") { return "The address must start with rtsp://" }
        if URL(string: m)?.host?.isEmpty != false { return "The address needs the camera's own address after rtsp://, for example rtsp://192.168.1.50/stream1." }
        if !s.isEmpty, !s.lowercased().hasPrefix("rtsp://") || URL(string: s)?.host?.isEmpty != false { return "The lighter address must start with rtsp:// too, or be left empty." }
        return nil
    }
    private var ok: Bool { why == nil }

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name, for example Front Gate", text: $name).accessibilityLabel("Camera name") }
                Section {
                    TextField("rtsp://192.168.1.50:554/stream1", text: $main).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).accessibilityLabel("Stream address")
                    TextField("Lighter stream (optional)", text: $sub).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .accessibilityLabel("Lighter stream address for the wall, optional")
                } header: { Text("Stream address") } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("For a camera or relay whose stream address you know. The second line is for its lighter stream, which the wall then uses. A login can be written into the address (rtsp://user:password@…); it is then kept in this app's own files on this device, not in the Keychain. If the password has an @ or # in it, write them as %40 and %23 (and / as %2F, ? as %3F).")
                        if let why { Text(why).foregroundStyle(.orange) }
                    }
                }
                Section {
                    Button { test() } label: { HStack { Text(testing ? "Asking that address…" : "Test This Address"); if testing { Spacer(); ProgressView() } } }
                        .disabled(testing || !main.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("rtsp://") || URL(string: main.trimmingCharacters(in: .whitespaces))?.host?.isEmpty != false)
                    if !tested.isEmpty { Label(tested, systemImage: testedGood ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(testedGood ? .green : .orange) }
                }
                Section { WallField(wall: $wall) } header: { Text("Wall") }
            }
            .navigationTitle("Add a Stream").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        lib.addStream(name: name.trimmingCharacters(in: .whitespaces), main: main.trimmingCharacters(in: .whitespaces), sub: sub.trimmingCharacters(in: .whitespaces), wall: wall)
                        dismiss()
                    }.disabled(!ok).fontWeight(.semibold)
                }
            }
        }
    }

    /// Asks the address once whether it has video to give. Nothing is saved.
    private func test() {
        let address = main.trimmingCharacters(in: .whitespaces)
        testing = true; tested = ""
        DispatchQueue.global(qos: .userInitiated).async {
            var creds: Credentials?
            if let u = URLComponents(string: address), let name = u.user, !name.isEmpty { creds = Credentials(user: name, password: u.password ?? "", allowPlain: true) }
            let r = CameraLogin.describe(address, creds)
            DispatchQueue.main.async {
                testing = false; testedGood = false
                switch r.status {
                case 200:
                    if let k = r.codec, k == "H264" || k == "H265" { testedGood = true; tested = "It answered with \(k == "H264" ? "H.264" : "H.265") video." }
                    else { tested = "It answered, but not with a kind of video Camdwell can show." }
                case 401, 403, -401: tested = "It asked for a login. Write one into the address: rtsp://user:password@…"
                case 404: tested = "Something answered, but it has no stream at that address. Check the part after the last slash."
                case 0: tested = "Nothing answered at that address from the network this device is on."
                default: tested = "It answered with an error (\(r.status))."
                }
            }
        }
    }
}

// MARK: settings

struct SettingsScreen: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var note = ""
    @State private var confirmRemove = false
    @State private var openRecorder: String?
    @State private var buying = false
    @ObservedObject private var plus = Plus.shared
    @AppStorage("keepAwake") private var keepAwake = true
    @AppStorage("lockOnOpen") private var lockOnOpen = false
    @AppStorage("monitorMode") private var monitor = false
    @ObservedObject private var gate = Gate.shared
    @State private var exported: URL?

    var body: some View {
        NavigationStack {
            Form {
                if !lib.recorders.isEmpty {
                    Section {
                        ForEach(lib.recorders, id: \.host) { r in
                            NavigationLink(value: r.host) {
                                ViewThatFits(in: .horizontal) {
                                    HStack { Text(r.host).lineLimit(1).fixedSize(); Spacer(); Text(r.saved ? "Login saved" : "Needs a login").foregroundStyle(r.saved ? .green : .orange).font(.callout).lineLimit(1).fixedSize() }
                                    VStack(alignment: .leading, spacing: 2) { Text(r.host); Text(r.saved ? "Login saved" : "Needs a login").foregroundStyle(r.saved ? .green : .orange).font(.callout) }
                                }
                            }
                        }
                    } header: { Text("Recorders") } footer: { Text("A recorder's login lets you look back through its footage from a camera's large view. It is kept in this device's Keychain.") }
                }
                Section {
                    Button { buying = true } label: {
                        HStack { Label("Camdwell Plus", systemImage: "rectangle.grid.3x2.fill"); Spacer()
                            Text(plus.unlocked ? "Unlocked" : (plus.product?.displayPrice ?? "")).foregroundStyle(.secondary).font(.callout) }
                    }
                } footer: { Text("Camdwell is free for up to \(Plus.freeCameras) cameras. Camdwell Plus, bought once, shows as many as you have.") }
                Section {
                    if lib.hasDemo { Button(role: .destructive) { lib.removeDemo() } label: { Label("Remove the Demonstration Cameras", systemImage: "trash").foregroundStyle(Color.readableRed) } }
                    else { Button { lib.addDemo(); dismiss() } label: { Label("Add Demonstration Cameras", systemImage: "play.rectangle") } }
                } footer: { Text("Six sample pictures that ship inside the app, for trying Camdwell without a camera. They do not count towards the free four.") }
                Section {
                    NavigationLink { ServerScreen() } label: {
                        HStack { Label("Camdwell Server", systemImage: "globe"); Spacer(); Text(lib.servers.isEmpty ? "Not set up" : "Set up").foregroundStyle(.secondary).font(.callout) }
                    }
                } header: { Text("Away from home") } footer: {
                    Text("If you run a Camdwell server and have given it a web address, its cameras can be watched from anywhere, without being on the cameras' network.")
                }
                Section {
                    Button { importing = true } label: { Label("Bring In a Camera List…", systemImage: "square.and.arrow.down") }
                    if let exported { ShareLink(item: exported) { Label("Send This Device's Camera List…", systemImage: "square.and.arrow.up") } }
                    if !note.isEmpty { Text(note).font(.callout).foregroundStyle(.secondary) }
                } header: { Text("Camera list") } footer: {
                    Text("A camera list is the cameras.json file of a copy of Camdwell: names, walls and addresses, never a login. Cameras that need no login come across complete. Cameras whose login is kept on the other device do not: find those again here, and they take their names and walls from the list.")
                }
                Section {
                    Toggle("Keep the Screen On", isOn: $keepAwake)
                } footer: { Text(monitor ? "Monitor mode is on, so the screen stays on whatever this is set to." : "While Camdwell is in front the screen does not dim or lock by itself.") }
                MonitorSettings()
                PiPSettings()
                Section {
                    Text("A widget on the Home Screen shows a camera's latest picture. A widget on the Lock Screen opens a camera and shows no picture.")
                } header: { Text("Widgets") } footer: {
                    Text("To add one, touch and hold the Home Screen or the Lock Screen and add a Camdwell widget. The picture is from when Camdwell last showed that camera, not live. It is kept on this device for the widget only, and none is kept while Lock Camdwell is on.")
                }
                Section {
                    Toggle("Lock Camdwell", isOn: $lockOnOpen)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Asks for Face ID, Touch ID or the passcode each time Camdwell is opened, so the cameras cannot be seen by someone who picks up this device unlocked.")
                        if gate.noPasscode { Text("The lock was switched off because this device has no passcode, so there was nothing to hold it. Set a passcode in the Settings app, then switch it on again.").foregroundStyle(.orange) }
                    }
                }
                Section {
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Remove All Cameras", systemImage: "trash").foregroundStyle(lib.cameras.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.readableRed)) }.disabled(lib.cameras.isEmpty)
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Link(destination: URL(string: "https://camdwell.com/support.html")!) { Label("Help and Support", systemImage: "questionmark.circle") }
                    Link(destination: URL(string: "https://camdwell.com/privacy.html")!) { Label("Privacy", systemImage: "hand.raised") }
                    Link(destination: URL(string: "https://camdwell.com")!) { Label("camdwell.com", systemImage: "safari") }
                        .accessibilityLabel("Camdwell website").accessibilityInputLabels(["camdwell.com", "Camdwell website"])
                } footer: { Text("Camdwell talks only to your cameras and recorders, and to your own Camdwell server if you set one up. No account, and nothing is sent to anyone else. Nothing is recorded on this device, except the latest picture of each camera that has a Home Screen widget.") }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $buying) { PlusScreen().lockCovered() }
            // a lock that cannot be held (no passcode on this device) is not left switched on
            .onChange(of: lockOnOpen) { _, on in
                if on, !Gate.canAsk { lockOnOpen = false; gate.noPasscode = true } else if on { gate.noPasscode = false }
                // the widgets' pictures go the moment the lock is switched on, not when Camdwell is next left
                WidgetFeed.shared.sync(thenSweep: false)
            }
            .navigationDestination(for: String.self) { RecorderLoginScreen(host: $0) }
            .navigationDestination(item: $openRecorder) { RecorderLoginScreen(host: $0) }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                let url: URL
                switch result {
                case .success(let u): url = u
                case .failure(let e): note = "That file could not be opened: \(e.localizedDescription)"; return
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let d: Data
                do { d = try Data(contentsOf: url) } catch { note = "That file could not be read: \(error.localizedDescription)"; return }
                note = SettingsScreen.importNote(lib.importList(d))
                refreshExport()          // the list to send now includes what came in
            }
            .confirmationDialog("Remove every camera from Camdwell on this device?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove All", role: .destructive) { lib.removeAll(); dismiss() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The cameras themselves are not changed. Every saved login (cameras, recorders, turn and zoom, a server) is removed from this device.") }
            .onAppear { refreshExport() }
            #if DEVTOOLS
            .onAppear { if let h = DevTest.arg("--dev-recorder") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { openRecorder = h } } }
            // `--dev-buy`: opens the Camdwell Plus screen, for the App Store review screenshot
            .onAppear { if DevTest.args.contains("--dev-buy") { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { buying = true } } }
            #endif
        }
    }

    /// The list is written out ready to be sent; it holds no logins.
    private func refreshExport() {
        guard !lib.cameras.isEmpty, let d = lib.exportList() else { exported = nil; return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Camdwell list", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent("cameras.json")
        exported = (try? d.write(to: u, options: .atomic)) != nil ? u : nil
    }

    static func importNote(_ r: (added: Int, skipped: Int)?) -> String {
        guard let r else { return "That file is not a Camdwell camera list." }
        if r.added == 0 && r.skipped == 0 { return "No new cameras were in that file." }
        var s = r.added == 1 ? "1 camera added." : "\(r.added) cameras added."
        if r.skipped > 0 { s += " \(r.skipped) left out because their login is kept on the other device: use Find Cameras for those." }
        return s
    }
}

struct RecorderLoginScreen: View {
    @EnvironmentObject var lib: Library
    let host: String
    @State private var confirmRemove = false
    @State private var user = "admin"
    @State private var password = ""
    @State private var checking = false
    @State private var outcome = ""
    @State private var good = false
    /// The login the recorder refused: the button stays off until the user name or password changes.
    @State private var refusedWith: String?
    private var loginKey: String { user.trimmingCharacters(in: .whitespaces) + "\n" + password }

    var body: some View {
        Form {
            Section {
                TextField("User name", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username).accessibilityLabel("User name")
                SecureField("Password", text: $password).textContentType(.password).accessibilityLabel("Password")
            } footer: { Text("The login of the recorder at \(host). Camdwell asks the recorder once whether it accepts it; a recorder locks an account after a few wrong passwords, so check it before trying again.") }
            Section {
                Button { save() } label: { HStack { Text(checking ? "Asking the recorder…" : "Save"); if checking { Spacer(); ProgressView() } } }
                    .disabled(checking || password.isEmpty || user.trimmingCharacters(in: .whitespaces).isEmpty || refusedWith == loginKey)
                if !outcome.isEmpty { Label(outcome, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(good ? .green : .orange) }
            }
            if lib.recorders.contains(where: { $0.host == host && $0.saved }) {
                Section {
                    Button("Remove This Login", role: .destructive) { confirmRemove = true }.foregroundStyle(Color.readableRed)
                        .confirmationDialog("Remove this recorder's login from this device?", isPresented: $confirmRemove, titleVisibility: .visible) {
                            Button("Remove", role: .destructive) { lib.removeNVRLogin(host: host); password = ""; good = true; outcome = "Removed from this device." }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("The recorder itself is not changed.") }
                } footer: { Text("Looking back through this recorder stops until a login is saved again.") }
            }
        }
        .navigationTitle(host).navigationBarTitleDisplayMode(.inline)
        .onAppear { if let u = lib.recorderUser(host: host), !u.isEmpty { user = u } }          // the saved user name, not always "admin"
        #if DEVTOOLS
        .onAppear {
            // `--dev-recorder-check <file>`: fills in this recorder's login from a logins file and presses Save
            if let p = DevTest.arg("--dev-recorder-check"), let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
               let m = try? JSONDecoder().decode([String: [String: String]].self, from: d), let cr = m[host] {
                user = cr["user"] ?? ""; password = cr["pass"] ?? ""
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { save() }
            }
        }
        #endif
    }

    private func save() {
        let u = user.trimmingCharacters(in: .whitespaces), p = password, key = loginKey
        // the camera list belongs to the main thread: what the check needs of it is read here, before it goes off to wait on the network
        let facts = lib.recorderFacts(host: host)
        checking = true; outcome = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let r = lib.checkRecorder(host: host, user: u, password: p, track: facts.track, vendor: facts.vendor)
            DispatchQueue.main.async {
                checking = false
                switch r {
                case .refused: good = false; refusedWith = key; outcome = "The recorder refused that login. Nothing was saved. Change the user name or password before trying again."
                case .ok: good = lib.saveNVRLogin(host: host, user: u, password: p); outcome = good ? "The recorder accepted it. Saved on this device." : "It could not be saved on this device."
                case .unknown: good = lib.saveNVRLogin(host: host, user: u, password: p); outcome = good ? "Saved, but not checked: \(host) cannot be reached from the network this device is on." : "It could not be saved on this device."
                }
                #if DEVTOOLS
                DevTest.say("recorder \(host): \(outcome)")
                #endif
            }
        }
    }
}


/// Connects this device to a Camdwell server by its web address, so its cameras can be watched from anywhere.
struct ServerScreen: View {
    @EnvironmentObject var lib: Library
    @State private var address = ""
    @State private var password = ""
    @State private var accessID = ""
    @State private var accessSecret = ""
    @State private var busy = false
    @State private var outcome = ""
    @State private var good = false
    @State private var confirmRemove = false
    @State private var advanced = false
    /// What the server refused (address, password and service token together): the button stays off until one changes.
    @State private var refusedWith: String?
    private var formKey: String { [ServerLink.tidy(address), password, accessID, accessSecret].joined(separator: "\n") }

    var body: some View {
        Form {
            Section {
                TextField("camdwell.example.net", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).accessibilityLabel("Server address")
                SecureField("The server's password", text: $password).textContentType(.password).accessibilityLabel("The server's password")
            } header: { Text("Server") } footer: {
                Text("The address you open the server's page at, and the password you sign in to that page with. The password is kept in this device's Keychain. A wrong password is not tried again by itself: the server shuts out sign-ins for five minutes after five wrong ones.")
            }
            Section {
                DisclosureGroup("Cloudflare Access", isExpanded: $advanced) {
                    TextField("Client ID", text: $accessID).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("Client ID")
                    SecureField("Client secret", text: $accessSecret).accessibilityLabel("Client secret")
                }
            } header: { Text("Advanced") } footer: {
                if advanced {
                    Text("Only if Cloudflare Access stands in front of the address: an app cannot fill in its sign-in page. Make a service token in Cloudflare (Zero Trust, Access controls, Service credentials), give it a Service Auth policy on the application, and paste its two parts here.")
                }
            }
            Section {
                Button { connect() } label: { HStack { Text(busy ? "Asking the server…" : (lib.servers.isEmpty ? "Connect" : "Connect Again and Refresh")); if busy { Spacer(); ProgressView() } } }
                    .disabled(busy || ServerLink.tidy(address).isEmpty || password.isEmpty || refusedWith == formKey)
                if !outcome.isEmpty { Label(outcome, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(good ? .green : .orange) }
            }
            if !lib.servers.isEmpty {
                Section {
                    ForEach(lib.servers, id: \.self) { s in
                        LabeledContent(URL(string: s)?.host ?? s, value: ServerScreen.count(lib.cameras.filter { $0.server == s }.count))
                    }
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Remove the Server's Cameras", systemImage: "trash").foregroundStyle(Color.readableRed) }
                } header: { Text("Set up") }
            }
        }
        .navigationTitle("Camdwell Server").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove the server's cameras from this device?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { for s in lib.servers { lib.removeServer(s) }; outcome = "Removed."; good = true; password = "" }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The server and its cameras are not changed. Its password is removed from this device.") }
        .onAppear {
            guard address.isEmpty, let s = lib.servers.first ?? UserDefaults.standard.string(forKey: "serverBase"), let a = ServerLink.shared.account(s) else { return }
            address = s; password = a.password; accessID = a.accessID ?? ""; accessSecret = a.accessSecret ?? ""
            advanced = !accessID.isEmpty
        }
    }

    static func count(_ n: Int) -> String { Library.count(n) }

    private func connect() {
        let base = ServerLink.tidy(address)
        let a = ServerAccount(base: base, password: password, accessID: accessID.trimmingCharacters(in: .whitespaces), accessSecret: accessSecret.trimmingCharacters(in: .whitespaces))
        let key = formKey
        busy = true; outcome = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let said = ServerScreen.connect(a, lib)
            DispatchQueue.main.async { busy = false; good = said.ok; outcome = said.text; if said.refused { refusedWith = key } }
        }
    }

    /// Saves the account, asks the server for its cameras and puts them on the walls. Waits on the network.
    static func connect(_ a: ServerAccount, _ lib: Library) -> (ok: Bool, text: String, refused: Bool) { lib.connect(server: a) }
}

/// Recent motion events kept by a paired Camdwell server. A camera's own NVR is not queried for events.
private struct ServerEventPreview: Identifiable {
    let id: String
    let camera: UUID
    let cameraName: String
    let serverBase: String
    let start: Double
    let end: Double
    let labels: [String: Double]
    let hasPicture: Bool

    var duration: Int { max(1, Int(end - start)) }
}

/// The event pictures already fetched, and the few requests for more that run at a time.
private enum ServerEventImageCache {
    /// Small pictures, a bounded number of them: the list is scrolled through, not kept.
    static let shared: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 150; return c }()
    private static let work: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 4; q.qualityOfService = .utility; return q }()
    private final class Gone: @unchecked Sendable {
        private let lock = NSLock(); private var gone = false
        var yes: Bool { get { lock.lock(); defer { lock.unlock() }; return gone } set { lock.lock(); gone = newValue; lock.unlock() } }
    }

    /// One event's picture. The request waits for the network, so it runs on a queue of its own (four at a time), and
    /// one whose card has scrolled away before its turn is not sent at all.
    static func fetch(_ base: String, _ id: String) async -> Data? {
        let gone = Gone()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Data?, Never>) in
                work.addOperation { done.resume(returning: gone.yes ? nil : ServerLink.shared.image(base, "/event/\(id).jpg")) }
            }
        } onCancel: { gone.yes = true }
    }
}

/// A small, phone-friendly event browser. It loads only recent metadata and asks for an event JPEG as its card appears.
struct EventsBrowser: View {
    @EnvironmentObject private var lib: Library
    @Environment(\.dismiss) private var dismiss
    let open: (SavedCamera, Date) -> Void

    @State private var events = [ServerEventPreview]()
    @State private var camera = ""
    @State private var loading = false
    @State private var note = ""
    @State private var request = 0

    private var paired: [(camera: SavedCamera, base: String, id: String)] {
        lib.cameras.compactMap { cam in
            guard let server = lib.lookBackServer(cam) else { return nil }
            return (cam, server.base, server.id)
        }
    }

    private var shown: [ServerEventPreview] {
        events.filter { camera.isEmpty || $0.camera.uuidString == camera }
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading && events.isEmpty {
                    ProgressView("Loading recent events…")
                } else if paired.isEmpty {
                    ContentUnavailableView("No Paired Server", systemImage: "externaldrive", description: Text("Event thumbnails are available for cameras recorded by a paired Camdwell server. Direct recorder event browsing is not available yet."))
                } else if shown.isEmpty {
                    ContentUnavailableView("No Recent Events", systemImage: "photo.on.rectangle.angled", description: Text(note.isEmpty ? "No events were found in the last three days." : note))
                } else {
                    List(shown) { event in
                        ServerEventCard(event: event) {
                            guard let cam = lib.cameras.first(where: { $0.id == event.camera }) else { return }
                            open(cam, Date(timeIntervalSince1970: event.start))
                        }
                        .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                    }
                    .listStyle(.plain)
                    .refreshable { load() }
                }
            }
            .navigationTitle("Recent Events")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !paired.isEmpty {
                        Menu {
                        Picker("Camera", selection: $camera) {
                            Text("Every camera").tag("")
                            ForEach(paired.map(\.camera).uniquedByID) { Text($0.name).tag($0.id.uuidString) }
                        }
                        } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                        .accessibilityLabel("Filter events by camera")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { load() } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(loading)
                        .accessibilityLabel("Refresh recent events")
                }
            }
            .overlay(alignment: .bottom) {
                if loading && !events.isEmpty { ProgressView().padding(.bottom, 12) }
            }
        }
        .task { load() }
    }

    private func load() {
        guard !loading else { return }
        request += 1
        let mine = request
        loading = true
        note = ""
        let cameras = paired
        let from = Int(Date().addingTimeInterval(-3 * 86_400).timeIntervalSince1970)
        let to = Int(Date().timeIntervalSince1970 + 60)

        DispatchQueue.global(qos: .userInitiated).async {
            var fetched = [ServerEventPreview]()
            var failed = [String]()
            let groups = Dictionary(grouping: cameras, by: \.base)
            for (base, members) in groups {
                let result = ServerLink.shared.call(base, "/api/events?from=\(from)&to=\(to)")
                guard result.status == 200 else {
                    failed.append(URL(string: base)?.host ?? base)
                    continue
                }
                let byServerID = Dictionary(members.map { ($0.id, $0.camera.id) }, uniquingKeysWith: { first, _ in first })
                let byLocalID = Dictionary(members.map { ($0.camera.id, $0.camera) }, uniquingKeysWith: { first, _ in first })
                for raw in result.json["events"] as? [[String: Any]] ?? [] {
                    guard let id = raw["id"] as? String,
                          id.count == 16, id.allSatisfy(\.isHexDigit),
                          let serverID = raw["camera"] as? String,
                          let localID = byServerID[serverID],
                          let local = byLocalID[localID],
                          let start = raw["start"] as? Double,
                          let end = raw["end"] as? Double, end >= start else { continue }
                    let labels = (raw["labels"] as? [String: NSNumber] ?? [:]).mapValues(\.doubleValue)
                    fetched.append(ServerEventPreview(id: id, camera: localID, cameraName: local.name, serverBase: base,
                                                      start: start, end: end, labels: labels, hasPicture: raw["picture"] as? Bool == true))
                }
            }
            fetched.sort { $0.start > $1.start }
            // Keep the list and the number of possible thumbnail requests bounded on a phone.
            fetched = Array(fetched.prefix(100))
            let message = failed.isEmpty ? "" : "Could not load events from " + failed.joined(separator: ", ") + ". Check the server connection or update the server."
            DispatchQueue.main.async {
                guard request == mine else { return }
                events = fetched
                note = message
                loading = false
            }
        }
    }
}

private struct ServerEventCard: View {
    let event: ServerEventPreview
    let open: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: 12) {
                Group {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Color.white.opacity(0.08)
                            Image(systemName: event.hasPicture ? "arrow.clockwise" : "video.slash").foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 112, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 4) {
                    Text(event.cameraName).font(.headline).lineLimit(1)
                    Text(Date(timeIntervalSince1970: event.start), format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute().second())
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                    HStack(spacing: 5) {
                        Text("\(event.duration) s")
                        if event.labels.isEmpty { Text("· Movement") }
                        else { Text("· " + event.labels.keys.sorted().joined(separator: ", ")) }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "play.fill").font(.caption).foregroundStyle(.tint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(event.cameraName), \(Date(timeIntervalSince1970: event.start).formatted(date: .abbreviated, time: .shortened)), \(event.duration) seconds. Play event.")
        .task(id: "\(event.serverBase)/\(event.id)") {
            guard event.hasPicture else { return }
            let key = "\(event.serverBase)/\(event.id)" as NSString
            if let cached = ServerEventImageCache.shared.object(forKey: key) { image = cached; return }
            let base = event.serverBase, id = event.id
            let bytes = await ServerEventImageCache.fetch(base, id)
            guard !Task.isCancelled, let bytes, let decoded = UIImage(data: bytes) else { return }
            ServerEventImageCache.shared.setObject(decoded, forKey: key, cost: bytes.count)
            image = decoded
        }
    }
}

private extension Array where Element == SavedCamera {
    var uniquedByID: [SavedCamera] {
        var ids = Set<UUID>()
        return filter { ids.insert($0.id).inserted }
    }
}
