import SwiftUI
import CamKit

/// The main window is made by hand rather than by a SwiftUI WindowGroup: a WindowGroup sometimes restores "no windows"
/// from the last run and the app then starts with nothing on screen, which a newcomer cannot recover from.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let lib = Library()
    let setup = SetupModel()
    let playback = Playback()
    private var window: NSWindow?

    func applicationWillFinishLaunching(_ n: Notification) {
        // Without this AppKit takes a stray launch argument for a file to open.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO", "NSQuitAlwaysKeepsWindows": false])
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
        Settings { Text("Homestead keeps camera logins in your Keychain. Use Add Cameras in the main window to find more cameras.").padding(24).frame(width: 420) }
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
        .onAppear { DevTest.start(lib: lib, setup: setup, playback: playback) { showSetup = false } }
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
            GeometryReader { g in
                let n = lib.cameras.count
                let cols = WallView.columns(n, g.size)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
                        ForEach(lib.cameras) { cam in
                            TileView(cam: cam, main: false)
                                .aspectRatio(16 / 9, contentMode: .fit)
                                .onTapGesture { enlarged = cam }
                                .contextMenu {
                                    Button("Rename…") { newName = cam.name; renaming = cam }
                                    Button("Remove from Homestead", role: .destructive) { lib.remove(cam) }
                                }
                        }
                    }
                    .padding(10)
                }
            }
            TimelineBar().padding(.horizontal, 10).padding(.bottom, 10)
            }
            if let cam = enlarged {
                Color.black.opacity(0.92).ignoresSafeArea().onTapGesture { enlarged = nil }
                TileView(cam: cam, main: true)
                    .padding(24)
                    .onTapGesture { enlarged = nil }
                    .transition(.opacity)
                VStack { HStack { Spacer(); Button { enlarged = nil } label: { Image(systemName: "xmark.circle.fill").font(.title) }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.8)).keyboardShortcut(.cancelAction).padding(14) }; Spacer() }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { addCameras() } label: { Label("Add Cameras", systemImage: "plus") }.help("Look for more cameras on your network")
            }
        }
        .navigationTitle(lib.cameras.count == 1 ? "1 camera" : "\(lib.cameras.count) cameras")
        .alert("Rename camera", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let c = renaming { lib.rename(c, newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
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

struct TileView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var pb: Playback
    let cam: SavedCamera
    let main: Bool
    @StateObject private var player = LivePlayer()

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
            Text(cam.name).font(.system(size: main ? 14 : 11, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.55), in: .capsule).foregroundStyle(.white).padding(8)
        }
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.15), lineWidth: 1))
        .contentShape(.rect)
        .onAppear {
            if main { player.replayAs = cam.id.uuidString; Players.enlarged = { [weak player] in player } }
            else { player.recordAs = cam.id.uuidString; Players.all[cam.id] = { [weak player] in player } }
            if let (url, c) = lib.stream(cam, main: main) { player.play(url, c); pb.join(player) }
            else { player.status = "This camera's login is missing from the Keychain. Remove it and add it again." }
        }
        .onDisappear { player.stop(); if main { Players.enlarged = nil } else { Players.all[cam.id] = nil } }
    }
}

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
