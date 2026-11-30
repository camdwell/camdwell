import SwiftUI
import UniformTypeIdentifiers
import CamKit

// MARK: finding cameras

struct FindScreen: View {
    @EnvironmentObject var lib: Library
    @ObservedObject var model: SetupModel
    @Environment(\.dismiss) private var dismiss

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
                    if model.connected > 0 { Button("Add \(model.connected)") { _ = model.finish(into: lib); if model.note.isEmpty { dismiss() } }.fontWeight(.semibold) }
                }
            }
        }
        // cameras that signed in go onto the wall however this screen is closed
        .onDisappear { if model.connected > 0 { _ = model.finish(into: lib) } }
        .onAppear {
            model.existing = Set(lib.cameras.map { $0.ip })
            model.hinted = lib.hinted
            if model.phase == .welcome || model.rows.isEmpty { model.scan() }
        }
    }

    private var results: some View {
        Form {
            if !model.note.isEmpty { Section { Label(model.note, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
            Section {
                TextField("User name", text: $model.user).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                SecureField("Password", text: $model.password).textContentType(.password)
                Button { model.connect() } label: {
                    HStack { Text(model.phase == .connecting ? "Signing in…" : "Sign In to the Ticked Cameras"); if model.phase == .connecting { Spacer(); ProgressView() } }
                }
                .disabled(model.phase == .connecting || model.password.isEmpty || model.waiting == 0)
            } header: { Text("The cameras' login") } footer: {
                Text(model.refused > 0 ? "\(model.refused) refused that login. Type their login and sign in again: only those are asked. Cameras lock after a few wrong passwords, so nothing is tried twice for you."
                     : "The user name and password you use for the cameras themselves. Each camera is asked once per press.")
            }
            Section {
                if model.rows.isEmpty { Text("No cameras were found. Check that this device is on the same Wi-Fi as the cameras and that Camdwell is allowed to find devices on your local network (Settings, Privacy & Security, Local Network).").foregroundStyle(.secondary) }
                ForEach($model.rows) { $row in
                    Toggle(isOn: $row.selected) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(FindScreen.title(row.device)).lineLimit(1)
                            Text(row.device.ip + " · " + FindScreen.state(row)).font(.caption).foregroundStyle(FindScreen.colour(row.state)).lineLimit(2)
                        }
                    }
                    .disabled(row.state == .have || row.state == .trying || { if case .ok = row.state { return true } else { return false } }())
                }
            } header: { Text(model.rows.isEmpty ? "Found" : "Found \(model.rows.count)") }
            Section {
                HStack {
                    TextField("192.168.1.50", text: $model.manualIP).keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
                    Button("Add") { model.addManual() }.disabled(ipValue(model.manualIP.trimmingCharacters(in: .whitespaces)) == nil)
                }
                Button("Look Again") { model.scan() }.disabled(model.phase == .connecting)
            } header: { Text("A camera that was not found") } footer: { Text("Type its address. Its login may then be sent without scrambling if the camera asks for that.") }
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
        case .have: return "Already on your wall"
        }
    }
    static func colour(_ s: SetupModel.Status) -> Color {
        switch s { case .ok: return .green; case .wrong, .noVideo, .unreachable: return .orange; default: return .secondary }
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

    private var ok: Bool {
        guard let u = URL(string: main.trimmingCharacters(in: .whitespaces)), u.scheme == "rtsp", let h = u.host, !h.isEmpty else { return false }
        let s = sub.trimmingCharacters(in: .whitespaces)
        return !name.trimmingCharacters(in: .whitespaces).isEmpty && (s.isEmpty || URL(string: s)?.scheme == "rtsp")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name, for example Front Gate", text: $name) }
                Section {
                    TextField("rtsp://192.168.1.50:554/stream1", text: $main).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("Lighter stream for the wall (optional)", text: $sub).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                } header: { Text("Stream address") } footer: {
                    Text("For a camera or relay whose stream address you know. A login can be written into the address (rtsp://user:password@…); it is then kept in this app's own files on this device, not in the Keychain.")
                }
                Section { TextField("Home", text: $wall) } header: { Text("Wall") }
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
                    if lib.hasDemo { Button(role: .destructive) { lib.removeDemo() } label: { Label("Remove the Demonstration Cameras", systemImage: "trash") } }
                    else { Button { lib.addDemo(); dismiss() } label: { Label("Add Demonstration Cameras", systemImage: "play.rectangle") } }
                } footer: { Text("Six sample pictures that ship inside the app, for trying Camdwell without a camera. They do not count towards the free four.") }
                Section {
                    NavigationLink { ServerScreen() } label: {
                        HStack { Label("Camdwell Server", systemImage: "globe"); Spacer(); Text(lib.servers.isEmpty ? "Not set up" : "Connected").foregroundStyle(.secondary).font(.callout) }
                    }
                } header: { Text("Away from home") } footer: {
                    Text("If you run a Camdwell server and have given it a web address, its cameras can be watched from anywhere, without being on the cameras' network.")
                }
                Section {
                    Button { importing = true } label: { Label("Bring In a Camera List…", systemImage: "square.and.arrow.down") }
                    if !note.isEmpty { Text(note).font(.callout).foregroundStyle(.secondary) }
                } header: { Text("Camera list") } footer: {
                    Text("Choose the cameras.json file from another copy of Camdwell. Cameras that need no login come across with their names and walls. Cameras whose login is in the other device's Keychain do not: find those again here.")
                }
                Section {
                    Toggle("Keep the Screen On", isOn: $keepAwake)
                } footer: { Text("While Camdwell is in front the screen does not dim or lock by itself. Pull the wall down to connect to every camera on it again.") }
                Section {
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Remove All Cameras", systemImage: "trash") }.disabled(lib.cameras.isEmpty)
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Link(destination: URL(string: "https://camdwell.com")!) { Label("camdwell.com", systemImage: "safari") }
                } footer: { Text("Camdwell talks to your cameras and recorders and nothing else. No account, nothing sent anywhere. Nothing is recorded on this device.") }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $buying) { PlusScreen() }
            .navigationDestination(for: String.self) { RecorderLoginScreen(host: $0) }
            .navigationDestination(item: $openRecorder) { RecorderLoginScreen(host: $0) }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let d = try? Data(contentsOf: url) else { note = "That file could not be read."; return }
                note = SettingsScreen.importNote(lib.importList(d))
            }
            .confirmationDialog("Remove every camera from Camdwell on this device?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove All", role: .destructive) { lib.removeAll(); dismiss() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The cameras themselves are not changed. Saved camera logins are removed from this device.") }
            #if DEVTOOLS
            .onAppear { if let h = DevTest.arg("--dev-recorder") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { openRecorder = h } } }
            // `--dev-buy`: opens the Camdwell Plus screen, for the App Store review screenshot
            .onAppear { if DevTest.args.contains("--dev-buy") { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { buying = true } } }
            #endif
        }
    }

    static func importNote(_ r: (added: Int, skipped: Int)) -> String {
        if r.added == 0 && r.skipped == 0 { return "No new cameras were in that file." }
        var s = r.added == 1 ? "1 camera added." : "\(r.added) cameras added."
        if r.skipped > 0 { s += " \(r.skipped) left out because their login is kept on the other device: use Find Cameras for those." }
        return s
    }
}

struct RecorderLoginScreen: View {
    @EnvironmentObject var lib: Library
    let host: String
    @State private var user = "admin"
    @State private var password = ""
    @State private var checking = false
    @State private var outcome = ""
    @State private var good = false

    var body: some View {
        Form {
            Section {
                TextField("User name", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                SecureField("Password", text: $password).textContentType(.password)
            } footer: { Text("The login of the recorder at \(host). Camdwell asks the recorder once whether it accepts it; a recorder locks an account after a few wrong passwords, so check it before trying again.") }
            Section {
                Button { save() } label: { HStack { Text(checking ? "Asking the recorder…" : "Save"); if checking { Spacer(); ProgressView() } } }
                    .disabled(checking || password.isEmpty || user.trimmingCharacters(in: .whitespaces).isEmpty)
                if !outcome.isEmpty { Label(outcome, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(good ? .green : .orange) }
            }
        }
        .navigationTitle(host).navigationBarTitleDisplayMode(.inline)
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
        let u = user.trimmingCharacters(in: .whitespaces), p = password
        checking = true; outcome = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let r = lib.checkRecorder(host: host, user: u, password: p)
            DispatchQueue.main.async {
                checking = false
                switch r {
                case .refused: good = false; outcome = "The recorder refused that login. Nothing was saved."
                case .ok: good = lib.saveNVRLogin(host: host, user: u, password: p); outcome = good ? "The recorder accepted it. Saved in the Keychain." : "It could not be saved on this device."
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

    var body: some View {
        Form {
            Section {
                TextField("camdwell.example.net", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                SecureField("The server's password", text: $password).textContentType(.password)
            } header: { Text("Server") } footer: {
                Text("The address you open the server's page at, and the password you sign in to that page with. The password is kept in this device's Keychain. A wrong password is not tried again by itself: the server shuts out sign-ins for five minutes after five wrong ones.")
            }
            Section {
                TextField("Client ID", text: $accessID).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Client secret", text: $accessSecret)
            } header: { Text("Cloudflare Access (only if you use it)") } footer: {
                Text("If Cloudflare Access stands in front of the address, an app cannot fill in its sign-in page. Make a service token in Cloudflare (Zero Trust, Access controls, Service credentials), give it a Service Auth policy on the application, and paste its two parts here.")
            }
            Section {
                Button { connect() } label: { HStack { Text(busy ? "Asking the server…" : (lib.servers.isEmpty ? "Connect" : "Connect Again and Refresh")); if busy { Spacer(); ProgressView() } } }
                    .disabled(busy || ServerLink.tidy(address).isEmpty || password.isEmpty)
                if !outcome.isEmpty { Label(outcome, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(good ? .green : .orange) }
            }
            if !lib.servers.isEmpty {
                Section {
                    ForEach(lib.servers, id: \.self) { s in
                        LabeledContent(URL(string: s)?.host ?? s, value: "\(lib.cameras.filter { $0.server == s }.count) cameras")
                    }
                    Button(role: .destructive) { for s in lib.servers { lib.removeServer(s) }; outcome = "Removed."; good = true; password = "" } label: { Label("Remove the Server's Cameras", systemImage: "trash") }
                } header: { Text("Connected") }
            }
        }
        .navigationTitle("Camdwell Server").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard address.isEmpty, let s = lib.servers.first ?? UserDefaults.standard.string(forKey: "serverBase"), let a = ServerLink.shared.account(s) else { return }
            address = s; password = a.password; accessID = a.accessID ?? ""; accessSecret = a.accessSecret ?? ""
        }
    }

    private func connect() {
        let base = ServerLink.tidy(address)
        let a = ServerAccount(base: base, password: password, accessID: accessID.trimmingCharacters(in: .whitespaces), accessSecret: accessSecret.trimmingCharacters(in: .whitespaces))
        busy = true; outcome = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let said = ServerScreen.connect(a, lib)
            DispatchQueue.main.async { busy = false; good = said.ok; outcome = said.text }
        }
    }

    /// Saves the account, asks the server for its cameras and puts them on the walls. Waits on the network.
    static func connect(_ a: ServerAccount, _ lib: Library) -> (ok: Bool, text: String) {
        let had = ServerLink.shared.account(a.base)
        guard ServerLink.shared.save(a) else { return (false, "The password could not be saved on this device.") }
        let (r, list) = ServerLink.shared.cameras(a.base)
        if r != .ok { if let had { ServerLink.shared.save(had) } else { ServerLink.shared.forget(a.base) } }
        switch r {
        case .ok:
            var n = (added: 0, removed: 0)
            DispatchQueue.main.sync { n = lib.syncServer(a.base, list) }
            return (true, list.isEmpty ? "Connected, but the server has no cameras yet." : "Connected: \(list.count) cameras\(n.added > 0 ? ", \(n.added) new" : ""). Those on the server's main wall are on the wall called Remote.")
        case .wrongPassword: return (false, "The server refused that password. Nothing was saved. Check it before trying again.")
        case .locked: return (false, "The server is refusing sign-ins for five minutes, after too many wrong passwords.")
        case .needsSetup: return (false, "That server has no password yet. Open its page in a browser and choose one first.")
        case .access: return (false, "Cloudflare Access is in front of that address and wants a sign-in. Add a service token below.")
        case .unreachable(let why): return (false, why)
        }
    }
}
