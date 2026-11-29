import SwiftUI
import CamKit

/// The main window is made by hand rather than by a SwiftUI WindowGroup: a WindowGroup sometimes restores "no windows"
/// from the last run and the app then starts with nothing on screen, which a newcomer cannot recover from.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let lib: Library
    let setup = SetupModel()
    let playback = Playback()
    private var window: NSWindow?

    override init() {
        // Before anything reads a setting. (NSTreatUnknownArgumentsAsOpen: without it AppKit takes a stray launch argument for a file to open.)
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO", "NSQuitAlwaysKeepsWindows": false, "record": true, "recCapGB": 10])
        lib = Library()
        super.init()
    }

    func applicationDidFinishLaunching(_ n: Notification) { show() }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: RootView(setup: setup).environmentObject(lib).environmentObject(playback))
            host.sceneBridgingOptions = [.toolbars, .title]
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = "Homestead"
            w.isReleasedWhenClosed = false
            if !w.setFrameUsingName("HomesteadMain") { w.setContentSize(NSSize(width: 1280, height: 800)); w.center() }
            w.setFrameAutosaveName("HomesteadMain")
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { show() }
        return true
    }
}

@main
struct HomesteadCamerasApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings { SettingsView() }
    }
}

struct RootView: View {
    @EnvironmentObject var lib: Library
    @ObservedObject var setup: SetupModel
    @EnvironmentObject var playback: Playback
    @State private var showSetup = false

    var body: some View {
        Group {
            if lib.cameras.isEmpty || showSetup {
                SetupView(model: setup) { showSetup = false }
            } else {
                WallView(addCameras: { setup.phase = .welcome; setup.rows = []; showSetup = true })
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .onAppear {
            #if DEVTOOLS
            DevTest.start(lib: lib, setup: setup, playback: playback) { showSetup = false }
            #endif
        }
    }
}

/// Every camera, live, on one screen. Click one to see it large.
struct WallView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var pb: Playback
    var addCameras: () -> Void
    @State private var enlarged: SavedCamera?
    @State private var renaming: SavedCamera?
    @State private var newName = ""

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                if let cam = enlarged, lib.cameras.contains(where: { $0.id == cam.id }) {
                    EnlargedView(cam: lib.cameras.first { $0.id == cam.id } ?? cam) { enlarged = nil }
                } else {
                    GeometryReader { g in
                        let cols = WallView.columns(lib.cameras.count, g.size)
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
                                ForEach(lib.cameras) { cam in
                                    TileView(cam: cam, player: lib.player(cam), large: false)
                                        .aspectRatio(16 / 9, contentMode: .fit)
                                        .onTapGesture { enlarged = cam }
                                        .contextMenu {
                                            Button("Rename…") { newName = cam.name; renaming = cam }
                                            Button("Open This Camera's Own Settings Page") { if let u = URL(string: "http://\(cam.ip)") { NSWorkspace.shared.open(u) } }
                                            Divider()
                                            Button("Remove from Homestead", role: .destructive) { lib.remove(cam) }
                                        }
                                        .help("Click to see \(cam.name) large. Right-click to rename or remove it.")
                                }
                            }
                            .padding(10)
                            .frame(minHeight: g.size.height)          // a few cameras sit in the middle of a tall window, not at its top
                        }
                    }
                }
                if UserDefaults.standard.bool(forKey: "record") { TimelineBar().padding(.horizontal, 10).padding(.bottom, 10) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { addCameras() } label: { Label("Add Cameras", systemImage: "plus").labelStyle(.titleAndIcon) }.help("Look for more cameras on your network")
            }
        }
        .navigationTitle(title)
        .onAppear {
            #if DEVTOOLS
            if let i = DevTest.arg("--dev-enlarge").flatMap({ Int($0) }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if i < lib.cameras.count { enlarged = lib.cameras[i] } }
            }
            #endif
        }
        .alert("Rename camera", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let c = renaming { lib.rename(c, newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    var title: String {
        let n = lib.cameras.count
        let base = n == 1 ? "1 camera" : "\(n) cameras"
        return lib.offline == 0 ? base : base + " · \(lib.offline) not connected"
    }

    /// The number of columns that gives the largest 16:9 tiles for this many cameras in this much room.
    static func columns(_ n: Int, _ size: CGSize) -> Int {
        guard n > 0, size.width > 0, size.height > 0 else { return 1 }
        var best = 1
        var bestW: CGFloat = 0
        for c in 1...min(n, 8) {
            let rows = Int(ceil(Double(n) / Double(c)))
            let w = min(size.width / CGFloat(c), size.height / CGFloat(rows) * 16 / 9)
            if w > bestW { bestW = w; best = c }
        }
        return best
    }
}

/// One picture with its name and, when something is wrong, what is wrong in plain words.
struct TileView: View {
    let cam: SavedCamera
    @ObservedObject var player: LivePlayer
    let large: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            StreamView(player: player)
            if !player.live {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(player.status).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 6) {
                Text(cam.name).font(.system(size: large ? 14 : 11, weight: .semibold)).lineLimit(1)
                if !player.trouble.isEmpty {
                    Label(player.trouble, systemImage: "exclamationmark.triangle.fill").font(.system(size: large ? 12 : 10, weight: .semibold)).foregroundStyle(.yellow).lineLimit(1)
                        .help("This camera sends a complete picture only now and then, so its tile is slow to appear. In the camera's own settings, set the \"I-frame interval\" (or \"GOP\") of this stream to about twice its frame rate.")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.black.opacity(0.55), in: .capsule).foregroundStyle(.white).padding(8)
        }
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.15), lineWidth: 1))
        .contentShape(.rect)
    }
}

/// One camera filling the window in full quality, with its controls underneath. The wall keeps running (and recording) behind it.
struct EnlargedView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var pb: Playback
    let cam: SavedCamera
    var close: () -> Void
    @StateObject private var player = LivePlayer()

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { close() } label: { Label("All Cameras", systemImage: "chevron.left") }
                    .keyboardShortcut(.cancelAction).help("Back to all cameras (esc)")
                Spacer()
                Text([cam.maker, cam.model].compactMap { $0 }.joined(separator: " ") + " · " + cam.ip).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.top, 10)
            TileView(cam: cam, player: player, large: true)
                .padding(.horizontal, 10)
                .onTapGesture(count: 2) { close() }
            if cam.ptzProfile != nil, cam.ptzService != nil {
                if pb.live { PTZPad(cam: cam) }
                else { Text("Press Live to turn and zoom this camera.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 6) }
            }
        }
        .padding(.bottom, 8)
        .foregroundStyle(.white)
        .onAppear {
            player.replayAs = cam.id.uuidString
            Players.enlarged = { [weak player] in player }
            if let (url, c) = lib.stream(cam, main: true) { player.play(url, c); pb.join(player) }
            else { player.status = "This camera's login is missing from the Keychain. Remove it and add it again." }
        }
        .onDisappear { player.stop(); Players.enlarged = nil }
    }
}

struct SettingsView: View {
    @AppStorage("record") private var record = true
    @AppStorage("recCapGB") private var cap = 10
    @State private var size = Recorder.shared.bytesOnDisk
    @State private var confirm = false

    var body: some View {
        Form {
            Section {
                Toggle("Keep a rolling recording", isOn: $record)
                Picker("Use at most", selection: $cap) { ForEach([5, 10, 20, 50], id: \.self) { Text("\($0) GB").tag($0) } }.disabled(!record)
                LabeledContent("On this Mac now") { Text(String(format: "%.1f GB", Double(size) / 1e9)).monospacedDigit() }
                Button("Delete the Recording…") { confirm = true }.disabled(size == 0)
            } footer: {
                Text("The recording covers the last four hours or so, so you can look back at what just happened. It stays on this Mac and is never sent anywhere. Changes to the first two settings take effect the next time Homestead starts.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Text("Camera logins are kept in your Mac's Keychain. To add cameras, use Add Cameras in the main window; to rename or remove one, right-click its picture.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .confirmationDialog("Delete everything Homestead has recorded?", isPresented: $confirm) {
            Button("Delete the Recording", role: .destructive) { Recorder.shared.wipe(); size = Recorder.shared.bytesOnDisk }
        } message: { Text("This cannot be undone. Live pictures are not affected.") }
        .onAppear { size = Recorder.shared.bytesOnDisk }
    }
}

#if DEVTOOLS
/// Unattended runs used while developing: `--dev-setup <Homestead PTZ key> --dev-only ip,ip` walks the setup flow with a login
/// taken from the Homestead app's config; `--dev-report <file> --dev-after <seconds>` writes how every tile is doing and quits.
enum DevTest {
    static func arg(_ n: String) -> String? {
        let a = CommandLine.arguments
        return a.firstIndex(of: n).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
    }

    static func start(lib: Library, setup: SetupModel, playback: Playback, closeSetup: @escaping () -> Void) {
        let args = CommandLine.arguments
        if args.contains("--dev-reset") { lib.removeAll() }
        if let key = arg("--dev-setup") {
            let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Homestead/config.json")
            guard let d = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let e = (o["ptz"] as? [String: Any])?[key] as? [String: Any], let u = e["user"] as? String, let p = e["pass"] as? String else {
                print("dev: no login under \(key)"); exit(2)
            }
            let only = Set((arg("--dev-only") ?? "").split(separator: ",").map(String.init))
            setup.scan {
                print("dev: scan found \(setup.rows.count) devices"); fflush(stdout)
                for i in setup.rows.indices { setup.rows[i].selected = only.isEmpty ? setup.rows[i].selected : only.contains(setup.rows[i].device.ip) }
                setup.user = u; setup.password = p
                setup.connect {
                    for r in setup.rows where r.selected { print("dev: \(r.device.ip) \(r.state)") }
                    let n = setup.finish(into: lib)
                    print("dev: \(n) pictures added"); fflush(stdout)
                    closeSetup()
                }
            }
        }
        if let path = arg("--dev-report") {
            let after = Double(arg("--dev-after") ?? "30") ?? 30
            // after `after` seconds live: look back 20 s for 5 s, return to live for 8 s, then say how each tile did
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                let before = Dictionary(uniqueKeysWithValues: lib.cameras.map { ($0.id, Players.all[$0.id]?()?.frames ?? 0) })
                playback.scrub(to: Date().timeIntervalSince1970 - 20, final: true); playback.playing = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    let replayed = Dictionary(uniqueKeysWithValues: lib.cameras.map { ($0.id, Players.all[$0.id]?()?.replayed ?? 0) })
                    let wasLive = playback.live
                    playback.goLive()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                        var rows = [[String: Any]]()
                        for c in lib.cameras {
                            let p = Players.all[c.id]?()
                            rows.append(["name": c.name, "ip": c.ip, "picture": c.picture, "live": p?.live ?? false, "frames": p?.frames ?? 0,
                                         "framesBeforeLookBack": before[c.id] ?? 0, "recordedFramesShown": replayed[c.id] ?? 0, "status": p?.status ?? "no tile"])
                        }
                        let out: [String: Any] = ["cameras": rows, "recordingBytes": Recorder.shared.bytesOnDisk, "lookBackEndedEarly": wasLive]
                        let data = (try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])) ?? Data()
                        try? data.write(to: URL(fileURLWithPath: path))
                        print("dev: report written"); fflush(stdout)
                        if !args.contains("--dev-stay") { exit(0) }
                    }
                }
            }
        }
    }
}
#endif
