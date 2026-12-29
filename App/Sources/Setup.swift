import SwiftUI
import CamKit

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
        .navigationTitle(lib.cameras.isEmpty ? "Camdwell" : "Add Cameras")
    }

    var welcome: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "video.fill").font(.system(size: 54)).foregroundStyle(.tint)
            Text(lib.cameras.isEmpty ? "Welcome to Camdwell" : "Add more cameras").font(.largeTitle.weight(.semibold))
            Text(lib.cameras.isEmpty ? "Camdwell finds the cameras on your network and shows them all on one screen. Your video stays on your network."
                 : "Camdwell looks at your network again. Cameras you already have stay as they are.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            Button { model.scan() } label: { Text(lib.cameras.isEmpty ? "Find my cameras" : "Look for cameras").frame(minWidth: 180) }
                .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            if lib.cameras.isEmpty {
                Text("macOS will ask to let Camdwell find devices on your local network. Choose Allow, or it cannot see your cameras.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            }
            Spacer()
            #if STORE
            if !lib.hasDemo { Button("Try the Demonstration Cameras") { lib.addDemo(); close() }.buttonStyle(.link) }
            #endif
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
            case .have: Text("already in Camdwell").foregroundStyle(.secondary)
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
                Text("Type the username and password you use for your cameras (leave the password empty if they have none). Camdwell tries it on each ticked device, at most twice, and keeps it in your Mac's Keychain.")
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
            if !lib.plusOpen, lib.cameras.filter({ !Library.isDemo($0) }).count + model.connected > 4 {
                Label("Camdwell shows 4 cameras for free. More can be added now; they are shown once Camdwell Plus is unlocked.", systemImage: "info.circle")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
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
