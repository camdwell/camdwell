import SwiftUI
import Combine
import ServiceManagement
import CamKit
#if STORE
import StoreKit
#endif

/// The main window is made by hand rather than by a SwiftUI WindowGroup: a WindowGroup sometimes restores "no windows"
/// from the last run and the app then starts with nothing on screen, which a newcomer cannot recover from.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let lib: Library
    let setup = SetupModel()
    let playback = Playback()
    let remote: RemoteAccess
    private var window: NSWindow?

    override init() {
        // Before anything reads a setting. (NSTreatUnknownArgumentsAsOpen: without it AppKit takes a stray launch argument for a file to open.)
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO", "NSQuitAlwaysKeepsWindows": false, "record": true, "recDays": 3.0, "keepAwake": true,
                                                  "detect": true, "recognise": true, "sensitivity": "medium", "sound": false])
        lib = Library()
        remote = RemoteAccess()
        super.init()
        remote.server.cameras = { [lib] in lib.cameras.filter { lib.alwaysOn($0) && !lib.locked($0) }.map { ($0.id, $0.name) } }
    }

    private var awake: NSObjectProtocol?
    private var lastServerSync = Date.distantPast

    /// Coming back to Camdwell brings the server walls into step, at most every five minutes.
    func applicationDidBecomeActive(_ n: Notification) {
        guard !lib.servers.isEmpty, Date().timeIntervalSince(lastServerSync) > 300 else { return }
        lastServerSync = Date()
        lib.syncServers()
    }
    private var awakeTimer: Timer?

    /// A recorder that dozes off records nothing: while recording or remote viewing is on, the Mac is kept from
    /// sleeping on its own (the screen may still turn off, and closing a laptop's lid still sleeps it).
    private func keepAwakeIfNeeded() {
        let need = !lib.cameras.isEmpty && (UserDefaults.standard.bool(forKey: "record") || remote.enabled) && UserDefaults.standard.bool(forKey: "keepAwake")
        if need, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Recording cameras") }
        if !need, let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        show()
        remote.start()
        lib.syncServers()               // a server's cameras, names and walls may have changed while Camdwell was closed
        lastServerSync = Date()
        keepAwakeIfNeeded()
        WidgetFeed.shared.start(lib: lib)
        #if STORE
        PlusGate.start(lib) { [weak self] in self?.show() }
        #endif
        awakeTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.keepAwakeIfNeeded() }
        #if DEVTOOLS
        DevTest.remote = remote
        #endif
    }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: RootView(setup: setup).environmentObject(lib).environmentObject(playback))
            host.sceneBridgingOptions = [.toolbars, .title]
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = "Camdwell"
            w.isReleasedWhenClosed = false
            if !w.setFrameUsingName("CamdwellMain") { w.setContentSize(NSSize(width: 1280, height: 800)); w.center() }
            w.setFrameAutosaveName("CamdwellMain")
            window = w
            Monitor.shared.start(lib: lib, window: w)
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ n: Notification) { Monitor.shared.rest() }

    /// A click on a camera's widget (camdwell://camera/<id>): the window comes forward with that camera shown large.
    func application(_ application: NSApplication, open urls: [URL]) {
        #if DEVTOOLS
        print("dev: asked to open \(urls.count) address(es)"); fflush(stdout)
        #endif
        guard let id = urls.lazy.compactMap({ WidgetShelf.camera(from: $0) }).first else { return }
        // (the window comes forward even for a camera that has since been removed: a click should never do nothing)
        show()
        guard let cam = lib.cameras.first(where: { $0.id == id }) else { return }
        if lib.group(of: cam) != lib.wall { lib.show(wall: lib.group(of: cam)) }
        WallCommands.shared.ask = id
        // the wall takes this up at once; if it is not on screen (the setup pages are), the click is let go, so that
        // the camera does not open by itself much later
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if WallCommands.shared.ask == id { WallCommands.shared.ask = nil } }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { show() }
        return true
    }
}

@main
struct CamdwellApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings { SettingsView(remote: delegate.remote, lib: delegate.lib) }
            .commands {
                CommandGroup(replacing: .importExport) {
                    Button("Import Camera List…") { CamdwellApp.importList(delegate.lib) }
                    Button("Export Camera List…") { CamdwellApp.exportList(delegate.lib) }
                    #if STORE
                    Divider()
                    DemoButtons(lib: delegate.lib) { delegate.show() }
                    #endif
                }
                #if STORE
                CommandGroup(after: .appInfo) {
                    Button("Camdwell Plus…") { delegate.show(); WallCommands.shared.buying = true }
                }
                CommandGroup(replacing: .help) {
                    Link("Camdwell Help and Support", destination: URL(string: "https://camdwell.com/mac-help.html")!)
                    Link("Privacy", destination: URL(string: "https://camdwell.com/privacy.html")!)
                }
                #endif
                CamdwellCommands(lib: delegate.lib)
            }
    }

    /// Tells the user a file could not be written, and why.
    static func report(_ what: String, _ error: Error) {
        let a = NSAlert()
        a.messageText = what
        a.informativeText = error.localizedDescription
        a.runModal()
    }

    /// Brings in a camera list saved by Camdwell on another device, or by another copy of Camdwell on this Mac.
    static func importList(_ lib: Library) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Choose a camera list saved by Camdwell (Export Camera List)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let a = NSAlert()
            if let r = lib.importList(try Data(contentsOf: url)) {
                a.messageText = r.added == 0 ? "No new cameras were added." : r.added == 1 ? "1 camera added." : "\(r.added) cameras added."
                if r.skipped > 0 { a.informativeText = r.skipped == 1
                    ? "1 camera was left out because its login is not kept on this Mac. Use Add Cameras to sign in to it: it gets the name and wall it has in the list."
                    : "\(r.skipped) cameras were left out because their logins are not kept on this Mac. Use Add Cameras to sign in to them: they get the names and walls they have in the list." }
            } else { a.messageText = "That file is not a Camdwell camera list." }
            a.runModal()
        } catch { report("The camera list could not be opened", error) }
    }

    /// Saves the camera list as a file that Camdwell on an iPhone or iPad can bring in (Settings there).
    static func exportList(_ lib: Library) {
        guard let d = lib.exportList() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Camdwell cameras.json"
        panel.message = "Cameras that need no login come across with their names and walls. Logins kept in this Mac's Keychain are not in the file."
        if panel.runModal() == .OK, let url = panel.url {
            do { try d.write(to: url, options: .atomic) } catch { report("The camera list could not be saved", error) }
        }
    }
}

/// What the Camera and Wall menus in the menu bar act on: the camera open large, and the wall on screen. The wall view fills it in.
final class WallCommands: ObservableObject {
    static let shared = WallCommands()
    /// Set once the "--open" launch argument has been acted on (a second window must not act on it again).
    static var opened = false
    @Published var open: SavedCamera?
    /// A camera asked for from outside the window (its widget was clicked): the wall shows it large and clears this.
    @Published var ask: UUID?
    /// True while the wall (not the setup pages) is on screen.
    @Published var shown = false
    /// True while the camera open large shows a recorder's or server's footage: the space key then holds that
    /// recording, not the wall's own.
    @Published var lookingBack = false
    /// The Camdwell Plus window is up (the Mac App Store's copy only).
    @Published var buying = false
    /// The wall is to be seen: the setup pages and a camera open large make way.
    static let wallNote = Notification.Name("showTheWall")
    var rename: (SavedCamera) -> Void = { _ in }
    var move: (SavedCamera, String) -> Void = { _, _ in }
    var moveToNew: (SavedCamera) -> Void = { _ in }
    var remove: (SavedCamera) -> Void = { _ in }
    var renameWall: () -> Void = {}
}

struct CamdwellCommands: Commands {
    @ObservedObject var lib: Library
    @ObservedObject private var wc = WallCommands.shared

    var body: some Commands {
        CommandMenu("Camera") {
            Button("Rename…") { if let c = wc.open { wc.rename(c) } }.disabled(wc.open == nil)
            Menu("Move to Wall") {
                ForEach(lib.walls, id: \.self) { w in
                    Button(w) { if let c = wc.open { wc.move(c, w) } }.disabled(wc.open.map { lib.group(of: $0) == w } ?? true)
                }
                Divider()
                Button("New Wall…") { if let c = wc.open { wc.moveToNew(c) } }
            }.disabled(wc.open == nil)
            Divider()
            Button("Remove from Camdwell…") { if let c = wc.open { wc.remove(c) } }.disabled(wc.open == nil)
        }
        CommandMenu("Wall") {
            Button("Rename This Wall…") { wc.renameWall() }.disabled(!wc.shown || lib.wall == "Home")
        }
    }
}

struct RootView: View {
    @EnvironmentObject var lib: Library
    @ObservedObject var setup: SetupModel
    @EnvironmentObject var playback: Playback
    @ObservedObject private var commands = WallCommands.shared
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
        #if STORE
        .sheet(isPresented: Binding(get: { commands.buying }, set: { commands.buying = $0 })) { PlusPanel(close: { commands.buying = false }) }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: WallCommands.wallNote)) { _ in showSetup = false }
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
    @State private var moving: SavedCamera?
    @State private var steering: SavedCamera?
    /// How many tiles sit side by side; 0 fits them all in the window.
    @AppStorage("tilesAcross") private var across = 0
    @State private var newWall = ""
    @State private var showEvents = false
    @State private var showRecordings = false
    @State private var removing: SavedCamera?
    @State private var renamingWall = false
    @State private var newWallName = ""
    /// Read here so that the strip appears and goes the moment recording is switched on or off.
    @AppStorage("record") private var recording = true
    @ObservedObject private var monitor = Monitor.shared
    @ObservedObject private var float = FloatWindow.shared
    @ObservedObject private var commands = WallCommands.shared
    #if STORE
    @Environment(\.requestReview) private var requestReview
    private var rating: RatingAsk { RatingAsk(ask: { requestReview() }, busy: { inUse || enlarged != nil || Monitor.on }) }
    #endif
    /// Something is open over the wall, so monitor mode leaves it as it is.
    private var inUse: Bool {
        enlarged != nil || showEvents || showRecordings || renaming != nil || moving != nil || steering != nil || removing != nil || renamingWall || commands.buying || !pb.live
    }
    /// A click on a tile: the camera large, or what a camera past the free ones needs.
    private func show(_ cam: SavedCamera) { if lib.locked(cam) { commands.buying = true } else { enlarged = cam } }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                if let cam = enlarged, lib.cameras.contains(where: { $0.id == cam.id }), !lib.locked(cam) {
                    // the arrow keys move to the camera before or after this one on the wall; past the last comes the first
                    EnlargedView(cam: lib.cameras.first { $0.id == cam.id } ?? cam, close: { enlarged = nil }, step: { by in
                        let l = lib.visible.filter { !lib.locked($0) }
                        guard l.count > 1, let i = l.firstIndex(where: { $0.id == cam.id }) else { return }
                        enlarged = l[((i + by) % l.count + l.count) % l.count]
                    })
                    .id(cam.id)
                } else {
                    GeometryReader { g in
                        let cols = across > 0 ? across : WallView.columns(lib.visible.count, g.size)
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
                                ForEach(lib.visible) { cam in
                                    let locked = lib.locked(cam)
                                    Group { if locked { LockedTile(cam: cam) } else { TileView(cam: cam, player: lib.player(cam), large: false) } }
                                        .aspectRatio(16 / 9, contentMode: .fit)
                                        .onTapGesture { show(cam) }
                                        // a tile opens with Return or Space too, and VoiceOver sees it as a button
                                        .focusable()
                                        .onKeyPress(.return) { show(cam); return .handled }
                                        .onKeyPress(.space) { show(cam); return .handled }
                                        .accessibilityElement(children: .ignore)
                                        .accessibilityLabel(cam.name)
                                        .accessibilityAddTraits(.isButton)
                                        .accessibilityValue(locked ? "Locked" : "")
                                        .accessibilityHint(locked ? "Opens Camdwell Plus, which shows more than 4 cameras" : "")
                                        .accessibilityAction { show(cam) }
                                        .contextMenu {
                                            Button("Rename…") { newName = cam.name; renaming = cam }
                                            Button("Move to Another Wall…") { newWall = lib.group(of: cam); moving = cam }
                                            Menu("Movement on This Camera") {
                                                let id = cam.id.uuidString
                                                Picker("Movement", selection: Binding(get: { Detection.level(id) }, set: { Detection.setLevel(id, $0) })) {
                                                    ForEach([("", "The Same as the Other Cameras"), ("low", "Only Large Movement"), ("medium", "Normal"), ("high", "Small Movement Too"), ("off", "Nothing: Leave This Camera Out")], id: \.0) { v, title in
                                                        Text(title).tag(v)
                                                    }
                                                }.pickerStyle(.inline)
                                            }
                                            if !locked { Button(float.camera == cam.id ? "Stop Floating" : "Float in a Small Window") { FloatWindow.shared.toggle(cam, lib: lib) } }
                                            if cam.mainURL != nil, cam.server == nil, !Library.isDemo(cam) { Button("Turn and Zoom…") { steering = cam } }
                                            if cam.mainURL == nil {
                                                Button("Open This Camera's Own Settings Page") { if let u = URL(string: "http://\(cam.ip)") { NSWorkspace.shared.open(u) } }
                                            }
                                            Divider()
                                            Button("Remove from Camdwell…", role: .destructive) { removing = cam }
                                        }
                                        .help(locked ? "Click to see what Camdwell Plus is. Right-click to rename or remove this camera." : "Click to see \(cam.name) large. Right-click to rename or remove it.")
                                }
                            }
                            .padding(10)
                            .frame(minHeight: g.size.height)          // a few cameras sit in the middle of a tall window, not at its top
                        }
                    }
                }
                // the recording strip belongs only to walls that are actually recorded here, not to view-only walls from a recorder
                if recording, !monitor.hidden, lib.visible.contains(where: { lib.alwaysOn($0) && !lib.locked($0) }) {
                    RecordingNotice()
                    TimelineBar(camOpen: enlarged != nil && lib.visible.count > 1).padding(.horizontal, 10).padding(.bottom, 10)
                }
            }
            // monitor mode's night: the wall is darkened, and a move of the pointer lifts it
            if monitor.dark > 0 { Color.black.opacity(monitor.dark).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true) }
        }
        .onChange(of: inUse, initial: true) { _, busy in monitor.busy = busy }
        // the system's own controls over the black picture area draw their dark look whatever the window's appearance (the toolbar is not touched)
        .environment(\.colorScheme, .dark)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                if lib.walls.count > 1 {
                    Menu {
                        Picker("Wall", selection: Binding(get: { lib.wall }, set: { w in enlarged = nil; lib.show(wall: w) })) {
                            ForEach(lib.walls, id: \.self) { w in Text(w).tag(w) }
                        }.pickerStyle(.inline)
                    } label: {
                        Label(lib.wall, systemImage: "rectangle.grid.2x2").labelStyle(.titleAndIcon)
                    }.help("Choose which wall to show")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Tiles across", selection: $across) {
                        Text("Fit All in the Window").tag(0)
                        ForEach([1, 2, 3, 4, 5, 6, 8], id: \.self) { n in Text("\(n) Across").tag(n) }
                    }.pickerStyle(.inline)
                } label: { Label("Tiles", systemImage: "square.grid.3x3").labelStyle(.titleAndIcon) }
                .help("How many tiles sit side by side")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showEvents = true } label: { Label("Events", systemImage: "figure.walk.motion").labelStyle(.titleAndIcon) }
                    .keyboardShortcut("e", modifiers: .command).help("What your cameras saw (⌘E)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showRecordings = true } label: { Label("Recordings", systemImage: "list.bullet.rectangle").labelStyle(.titleAndIcon) }
                    .keyboardShortcut("r", modifiers: .command).help("Everything that is recorded, as a list (⌘R)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { addCameras() } label: { Label("Add Cameras", systemImage: "plus").labelStyle(.titleAndIcon) }.help("Look for more cameras on your network")
            }
        }
        .sheet(isPresented: $showEvents) {
            EventsView(open: { cam, e in
                showEvents = false
                enlarged = cam
                pb.scrub(to: e.start - 3, final: true); pb.playing = true
            }, openServer: { cam, at in
                showEvents = false
                // the camera is shown on its own wall, large, playing its server's recording from that moment
                if lib.group(of: cam) != lib.wall { lib.show(wall: lib.group(of: cam)) }
                enlarged = cam
                LookBackRequest.ask(cam.id, at)
            }, close: { showEvents = false }).environmentObject(lib)
        }
        .sheet(isPresented: $showRecordings) {
            RecordingsView(play: { cam, row in
                showRecordings = false
                // the camera is shown on its own wall, large
                if lib.group(of: cam) != lib.wall { lib.show(wall: lib.group(of: cam)) }
                enlarged = cam
                let at = row.start + 0.5
                if row.kind == "mac" {
                    // this Mac's own recording: the wall's clock goes there, and every tile follows
                    pb.scrub(to: at, final: true); pb.playing = true
                } else {
                    LookBackRequest.ask(cam.id, Date(timeIntervalSince1970: at))
                }
            }, close: { showRecordings = false }).environmentObject(lib)
        }
        .navigationTitle(title)
        .onAppear {
            // the menu bar's Camera and Wall menus act through these
            let wc = WallCommands.shared
            wc.shown = true
            wc.rename = { cam in newName = cam.name; renaming = cam }
            wc.move = { cam, w in lib.move(cam, toWall: w); enlarged = nil }
            wc.moveToNew = { cam in newWall = lib.group(of: cam); moving = cam }
            wc.remove = { cam in removing = cam }
            wc.renameWall = { newWallName = lib.wall; renamingWall = true }
            wc.open = enlarged
            // "--open Garden" on the command line starts with that camera filling the window
            if !WallCommands.opened, let i = CommandLine.arguments.firstIndex(of: "--open"), i + 1 < CommandLine.arguments.count {
                WallCommands.opened = true
                let name = CommandLine.arguments[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if enlarged == nil { enlarged = lib.visible.first { $0.name == name } } }
            }
            #if DEVTOOLS
            if let i = DevTest.arg("--dev-enlarge").flatMap({ Int($0) }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if i < lib.visible.count { enlarged = lib.visible[i] } }
            }
            #endif
        }
        #if DEVTOOLS
        .onReceive(NotificationCenter.default.publisher(for: DevTest.recordingsNote)) { _ in showRecordings = true }
        .onReceive(NotificationCenter.default.publisher(for: DevTest.eventsNote)) { _ in showEvents = true }
        #endif
        .onChange(of: enlarged) { was, cam in
            #if STORE
            if let was, cam == nil { rating.watched(was) }
            #endif
            // (from an event, a recording or a widget: a camera past the free ones is not shown large either)
            if let cam, lib.locked(cam) { enlarged = nil; commands.buying = true; return }
            WallCommands.shared.open = cam
        }
        .onReceive(NotificationCenter.default.publisher(for: WallCommands.wallNote)) { _ in enlarged = nil }
        .onChange(of: commands.buying) { _, on in if on { showEvents = false; showRecordings = false } }
        .onReceive(WallCommands.shared.$ask) { id in
            guard let id else { return }
            DispatchQueue.main.async { WallCommands.shared.ask = nil }
            guard let cam = lib.cameras.first(where: { $0.id == id }) else { return }
            showEvents = false; showRecordings = false
            renaming = nil; moving = nil; steering = nil; removing = nil; renamingWall = false
            enlarged = cam
        }
        .onDisappear { WallCommands.shared.shown = false; WallCommands.shared.open = nil }
        .confirmationDialog("Remove \(removing?.name ?? "this camera") from Camdwell?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { cam in
            Button("Remove", role: .destructive) { if enlarged?.id == cam.id { enlarged = nil }; FloatWindow.shared.closeIfShowing(cam.id); lib.remove(cam); removing = nil }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { _ in Text("The camera itself is not changed. Its saved login and its events are removed from this Mac.") }
        .alert("Rename This Wall", isPresented: $renamingWall) {
            TextField("Wall name", text: $newWallName)
            Button("Rename") { lib.renameWall(lib.wall, to: newWallName) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Home, the main wall, keeps its name.") }
        .sheet(item: $steering) { cam in PTZSetupForm(cam: cam) { steering = nil }.environmentObject(lib).formStyle(.grouped).frame(width: 460, height: 420) }
        .alert("Which wall should this camera be on?", isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
            TextField("Wall name", text: $newWall)
            Button("Move") { if let c = moving { lib.move(c, toWall: newWall); if enlarged?.id == c.id { enlarged = nil } }; moving = nil }
            Button("Cancel", role: .cancel) { moving = nil }
        } message: { Text("Type a new name to make a new wall. Home is the main wall.") }
        .alert("Rename Camera", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let c = renaming { lib.rename(c, newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    var title: String {
        let n = lib.visible.count
        let base = (lib.walls.count > 1 ? lib.wall + " · " : "") + (n == 1 ? "1 camera" : "\(n) cameras")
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

/// Shown above the timeline when the recording needs the user's attention (disk unplugged, disk nearly full).
struct RecordingNotice: View {
    @ObservedObject private var rec = Recorder.shared
    var body: some View {
        if !rec.notice.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(rec.notice).fixedSize(horizontal: false, vertical: true)
                Spacer()
                SettingsLink { Text("Open Settings") }
            }
            .font(.callout).foregroundStyle(.black)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.orange, in: .rect(cornerRadius: 12))
            .padding(.horizontal, 10).padding(.bottom, 8)
        }
    }
}

/// The tile of a camera past the free ones (the Mac App Store's copy): no picture, and a click says why.
struct LockedTile: View {
    let cam: SavedCamera
    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.title2)
                Text(cam.name).font(.callout.weight(.semibold)).lineLimit(1)
                Text("Camdwell Plus").font(.caption)
            }.foregroundStyle(.secondary).padding(8)
        }
        .clipShape(.rect(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.15), lineWidth: 1))
        .contentShape(.rect)
    }
}

/// One picture with its name and, when something is wrong, what is wrong in plain words.
struct TileView: View {
    let cam: SavedCamera
    @ObservedObject var player: LivePlayer
    let large: Bool
    /// A player that already has a picture (the lighter wall stream): shown underneath until this one is live, so enlarging is instant.
    var under: LivePlayer? = nil
    /// Said instead of the player's own words while there is no picture (the enlarged view, looking back through a recorder).
    var waiting: String? = nil

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            StreamView(player: player)
            // (a recording held at one picture has no stream, and its picture is the one to see)
            if !player.live, !player.held {
                if let under, under !== player, under.live {
                    StreamView(player: under)
                } else {
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(.white.opacity(0.7))
                        Text(waiting ?? player.status).font(.caption).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center).padding(.horizontal, 12)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            HStack(spacing: 6) {
                Text(cam.name).font(.system(size: large ? 14 : 11, weight: .semibold)).lineLimit(1).truncationMode(.middle).layoutPriority(1).help(cam.name)
                if !player.trouble.isEmpty {
                    Label(player.trouble, systemImage: "exclamationmark.triangle.fill").font(.system(size: large ? 12 : 10, weight: .semibold)).foregroundStyle(.yellow).lineLimit(1).truncationMode(.tail)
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
extension EnlargedView {
    /// The camera's newest complete picture as a JPEG file, saved where the user chooses or handed to the share menu.
    static func snapshot(_ cam: SavedCamera, _ player: LivePlayer, share: Bool) {
        guard let d = Snapshotter.shared.jpeg(cam.id, player, width: 8000) else { NSSound.beep(); return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "\(cam.name.replacingOccurrences(of: "/", with: "-")) \(f.string(from: Date())).jpg"
        if share {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            do { try d.write(to: url) } catch { CamdwellApp.report("The snapshot could not be prepared for sharing", error); return }
            // the picture belongs to whichever window has the camera, even when focus is in a menu or a panel
            guard let w = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first, let v = w.contentView else { try? FileManager.default.removeItem(at: url); return }
            let at = v.convert(w.mouseLocationOutsideOfEventStream, from: nil)
            NSSharingServicePicker(items: [url]).show(relativeTo: NSRect(x: at.x, y: at.y, width: 1, height: 1), of: v, preferredEdge: .minY)
            // the chosen service has read the file long before this; the temporary copy is not left lying about
            DispatchQueue.main.asyncAfter(deadline: .now() + 600) { try? FileManager.default.removeItem(at: url) }
        } else {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name
            panel.allowedContentTypes = [.jpeg]
            if panel.runModal() == .OK, let url = panel.url {
                do { try d.write(to: url, options: .atomic) } catch { CamdwellApp.report("The snapshot could not be saved", error) }
            }
        }
    }
}

/// A button that keeps only its picture where the row is short of room.
struct Tight: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.labelStyle(.iconOnly) } else { content.labelStyle(.titleAndIcon) }
    }
}

struct EnlargedView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var pb: Playback
    let cam: SavedCamera
    var close: () -> Void
    /// Moves to the next camera on the wall (1) or the one before (-1).
    var step: (Int) -> Void = { _ in }
    @StateObject private var player = LivePlayer()
    @ObservedObject private var float = FloatWindow.shared
    @AppStorage("sound") private var sound = false
    /// This camera's own Enhance switch (kept by `EnhanceSwitch`).
    @State private var enhanceOn = false
    @State private var enhancing = false
    /// The window is too narrow for every button's words: the buttons show their pictures only, so what the stream is
    /// (HD or SD, its size and how much data) stays readable in full.
    @State private var tight = false
    /// Set when the camera could not deliver its full-quality picture and the lighter one is shown instead.
    @State private var lighter = false
    /// Looking back through the recorder: true while recorded footage (not the live picture) is on screen.
    @State private var recorded = false
    /// A handle on the look-back strip is being dragged: the return to live waits until it is let go.
    @State private var stripDragged = false
    @State private var showLookBack = false
    @State private var lookWhen = Date().addingTimeInterval(-300)
    /// When the recorder's footage now playing began to show: with `lookWhen` this tells where in it the picture is.
    @State private var askedAt = Date()
    /// The stream chosen with the HD and SD buttons, kept from one camera to the next ("" until it is first chosen).
    @AppStorage("bigQuality") private var pref = ""
    /// Set when lighter footage was asked of a recorder that sent none, and its full-quality footage is shown instead.
    @State private var fuller = false
    /// Goes up with every stream asked for, so that a wait for an earlier one does not act on this one.
    @State private var asked = 0
    /// How fast the recording plays: 1 as it was recorded. Only a recording a Camdwell server plays itself can vary.
    @State private var speed = 1.0
    /// The moment the recording is held at, while it is held.
    @State private var pausedAt: Date?
    /// The exact moment the recording is to carry on from when it plays on (after a hold, a step, a change of speed).
    @State private var carryOnFrom: Date?
    /// A recording stopped coming and is asked for once more from its last picture: no picture has come since.
    @State private var stopWait = false
    /// The paired server's copy of this camera, while its recording is played because the recorder could not be reached.
    @State private var fallback: SavedCamera?
    /// Why looking back could not start, when it could not.
    @State private var lookNote = ""
    /// The longest the picture may stand still while a server sends what comes before the moment to carry on from.
    static let longestStandstill = 1.0

    /// The camera whose recording is played: this one, or its copy on a paired server (see `fallback`).
    private var source: SavedCamera { fallback ?? cam }
    /// Whether the recording playing can go faster or slower and be stepped through: one a Camdwell server plays itself.
    private var canVary: Bool { lib.variableSpeed(source) }
    /// The paired server's copy of this camera, for when its recorder cannot be reached. Only a camera already paired
    /// to that very server, over a safe address, is used: the server's saved login goes with the request.
    private var pairedRecording: SavedCamera? {
        guard cam.server == nil, let base = cam.recServer, let id = cam.recID,
              let paired = lib.cameras.first(where: { $0.server == base && $0.serverID == id && $0.serverRecords == true }),
              PlaybackFallback.validEndpoint(base, cameraID: id), ServerLink.shared.account(base) != nil else { return nil }
        return paired
    }
    /// The screen locks, the Mac goes to sleep or its screens do: nobody is watching a recording.
    private static let away: AnyPublisher<Void, Never> = Publishers.Merge3(
        DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked")).map { _ in () },
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification).map { _ in () },
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification).map { _ in () })
        .receive(on: DispatchQueue.main).eraseToAnyPublisher()

    /// What is said in place of a recording's picture while there is none.
    private var waiting: String? {
        guard recorded else { return nil }
        if player.ended { return "This recording has played to its end." }
        if !player.gaveUp.isEmpty { return player.gaveUp }
        if pausedAt != nil { return "The recording is paused." }
        if stopWait { return "The recording stopped coming. Asking for it again from its last picture…" }
        return "Asking for this time… If nothing appears, there is no footage from then, or it cannot be reached."
    }

    private var wantHD: Bool { StreamChoice.wantsHD(pref, cam) }
    /// The wall's player of this camera while its picture stands in for this view's own (which has none yet, or cannot
    /// connect: a camera that allows few viewers, a slow link). Its sound is then the sound heard.
    private var standIn: LivePlayer? {
        guard !recorded, pb.live, !player.live, let w = Players.wall[cam.id] else { return nil }
        return w !== player && w.live ? w : nil
    }
    /// Whether the wall's player supplies the sound: its picture is standing in, or this view's own stream came
    /// without a sound track (a camera that lets only so many listen) while the wall's has one.
    private var lends: Bool {
        if standIn != nil { return true }
        guard let w = Players.wall[cam.id] else { return false }
        return !recorded && pb.live && w !== player && w.live && w.hasSound && !player.hasSound
    }
    @State private var wallTurn = 0
    private var wallChanges: AnyPublisher<String, Never> {
        guard let w = Players.wall[cam.id] else { return Empty().eraseToAnyPublisher() }
        return w.$live.combineLatest(w.$hasSound).map { "\($0) \($1)" }.removeDuplicates().dropFirst().eraseToAnyPublisher()
    }
    /// Sends the sound of whichever player's picture is on screen to the speaker, and of no other.
    private func hear() {
        let borrowed = lends
        // never both at once: sound can reach this view's player a moment before its first picture does
        player.soundOn = sound && !borrowed
        guard let w = Players.wall[cam.id], w !== player else { return }
        if borrowed { w.enhanceFor = cam.id.uuidString }
        if w.soundOn != (sound && borrowed) { w.soundOn = sound && borrowed }
    }
    /// Whether what is on screen now has another stream to change to. (This Mac's own recording is of the lighter stream only.)
    private var canSwap: Bool { recorded ? lib.twoRecorded(source) : pb.live && lib.twoStreams(cam) }
    /// Which stream is on screen, where that is known.
    private var quality: String {
        if recorded { return fuller ? "hd" : lib.twoRecorded(source) ? (pref.isEmpty || wantHD ? "hd" : "sd") : "" }
        if !pb.live { return "sd" }
        return lighter ? "sd" : lib.twoStreams(cam) ? (wantHD ? "hd" : "sd") : ""
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { close() } label: { Label("All Cameras", systemImage: tight ? "square.grid.2x2" : "chevron.left") }       // alone, an arrow would look like "previous camera"
                    .modifier(Tight(on: tight))
                    .keyboardShortcut(.cancelAction).help("Back to all cameras (esc)")
                if lib.visible.filter({ !lib.locked($0) }).count > 1 {
                    Button { step(-1) } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut(.leftArrow, modifiers: []).help("The camera before this one on the wall (←)").accessibilityLabel("Previous camera")
                    Button { step(1) } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut(.rightArrow, modifiers: []).help("The next camera on the wall (→)").accessibilityLabel("Next camera")
                }
                if player.hasSound || (lends && Players.wall[cam.id]?.hasSound == true) {
                    Toggle(isOn: $sound) { Label(sound ? "Sound On" : "Sound Off", systemImage: sound ? "speaker.wave.2.fill" : "speaker.slash.fill").frame(width: tight ? nil : 92, alignment: .leading) }
                        .toggleStyle(.button).modifier(Tight(on: tight)).accessibilityLabel(sound ? "Sound On" : "Sound Off").keyboardShortcut("m", modifiers: [])
                        .help(pb.live || pb.rate == 1 ? "Hear this camera (M)" : "Sound plays at normal speed only")
                    // the switch and its settings are two buttons: pressing "Enhance" turns it on and off, like "Sound" beside it
                    Toggle(isOn: $enhanceOn) { Label(enhanceOn ? "Enhance On" : "Enhance Off", systemImage: "waveform").frame(width: tight ? nil : 104, alignment: .leading) }
                        .toggleStyle(.button).modifier(Tight(on: tight)).accessibilityLabel(enhanceOn ? "Enhance On" : "Enhance Off").keyboardShortcut("e", modifiers: [])
                        .help("Make this camera's sound clearer: less noise and echo, clearer voices (E)")
                    Button { enhancing.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                        .help("Adjust the sound enhancer").accessibilityLabel("Adjust the sound enhancer")
                        .popover(isPresented: $enhancing, arrowEdge: .top) { EnhancerPanel(camera: cam.id.uuidString, name: cam.name).frame(width: 320).darkPanel() }
                }
                Menu {
                    // with no picture of this view's own, the snapshot is of the wall's, which is what is on screen
                    Button("Save a Snapshot…") { EnlargedView.snapshot(cam, standIn ?? player, share: false) }
                    Button("Share a Snapshot…") { EnlargedView.snapshot(cam, standIn ?? player, share: true) }
                } label: { Label("Snapshot", systemImage: "camera") }
                .modifier(Tight(on: tight)).fixedSize().disabled(!pb.live || !(player.live || standIn != nil)).help("Save or share the live picture as it is now")
                Toggle(isOn: Binding(get: { float.camera == cam.id }, set: { _ in FloatWindow.shared.toggle(cam, lib: lib) })) {
                    Label(float.camera == cam.id ? "Floating" : "Float", systemImage: "pip")
                }
                .toggleStyle(.button).modifier(Tight(on: tight)).accessibilityLabel("Float").keyboardShortcut("f", modifiers: [])
                .help("Keep this camera in a small window over your other windows, live (F)")
                if player.full, standIn != nil {
                    Label(tight ? "Camera is full" : "This camera has no room for another viewer", systemImage: "person.2.slash").font(.callout).foregroundStyle(.yellow).lineLimit(1)
                        .help("A camera serves only so many viewers at once, and this one has refused another. Other programs are watching it: a recorder, another copy of Camdwell, the camera's own web page. Until one of them lets go, Camdwell shows the picture and plays the sound it already has for the wall, which is the lighter one.")
                } else if lighter {
                    Label("Showing the lighter picture", systemImage: "wifi.exclamationmark").font(.callout).foregroundStyle(.yellow).lineLimit(1)
                        .help("This camera's full-quality picture is not arriving fast enough to play, usually because its Wi-Fi or network link is slow or several programs are watching it at once. Camdwell is showing its lighter picture instead.")
                }
                if fuller {
                    Label("This recorder has only full-quality footage for this camera.", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                if !lookNote.isEmpty {
                    Label(lookNote, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.yellow).lineLimit(1).help(lookNote)
                }
                if recorded, fallback != nil {
                    Label(tight ? "From your server" : "Played by your Camdwell server", systemImage: "network").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .help("This camera's recorder could not be reached, so its recording is played by your Camdwell server instead.")
                }
                if recorded, !player.soundNote.isEmpty {
                    Label(player.soundNote, systemImage: "speaker.slash").font(.callout).foregroundStyle(.secondary).lineLimit(1).help(player.soundNote)
                }
                Spacer()
                // the first thing to give way when the window is narrow
                Text(EnlargedView.about(cam)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
                if player.live || !pb.live {
                    Text(StreamChoice.words(quality: quality, picture: player.picture, kbps: player.kbps)).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        .fixedSize().layoutPriority(1)          // never cut short: the buttons lose their words first
                        .help("The stream now playing, the size of its picture, and how much data it is using")
                }
                if canSwap {
                    // two buttons like the others in this row: a segmented control's unchosen half cannot be seen on the dark bar
                    // while the lighter picture stands in for HD, SD is what is playing
                    let chosen = lighter && !recorded ? "sd" : ((recorded && pref.isEmpty) || wantHD ? "hd" : "sd")
                    HStack(spacing: 4) {
                        ForEach(["hd", "sd"], id: \.self) { q in
                            Toggle(q.uppercased(), isOn: Binding(get: { chosen == q }, set: { on in if on, chosen != q { pref = q; swap() } }))
                                .toggleStyle(.button).accessibilityLabel(q == "hd" ? "HD, the full-quality stream" : "SD, the lighter stream")
                        }
                    }
                    .fixedSize()
                    .help("HD is the camera's full-quality stream. SD is its lighter one, which uses less data.")
                }
            }
            .padding(.horizontal, 12).padding(.top, 10)
            .background(GeometryReader { g in Color.clear.onAppear { tight = g.size.width < 1120 }.onChange(of: g.size.width) { _, w in tight = w < 1120 } })
            // while recorded footage is asked for, the live picture must not stand in for it
            TileView(cam: cam, player: player, large: true, under: recorded ? nil : lib.player(cam), waiting: waiting)
                .padding(.horizontal, 10)
                .onTapGesture(count: 2) { close() }
            // (not while the wall's own clock is looking back through this Mac's recording: its bar is the one in charge then)
            if lib.canLookBack(cam), pb.live || recorded {
                // the recorder's or server's footage, looked back through as on the iPhone
                LookBackStrip(cam: cam, server: lib.lookBackServer(source), recorded: recorded, player: player, canVary: canVary,
                              paused: pausedAt != nil, speed: speed, position: position(at:),
                              play: { lookWhen = $0; playRecorded() }, live: { playLive() },
                              pause: { if pausedAt == nil { pause() } else { resume() } }, setSpeed: setSpeed, step: stepPicture, dragging: $stripDragged)
                    .padding(.horizontal, 14).padding(.vertical, 4)
            }
            if cam.ptzProfile != nil, cam.ptzService != nil {
                if pb.live { PTZPad(cam: cam) }
                else { Text("Press Live to turn and zoom this camera.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 6) }
            }
        }
        .padding(.bottom, 8)
        .foregroundStyle(.white)
        .modifier(EnhanceSwitch(camera: cam.id.uuidString, on: $enhanceOn))
        .onAppear {
            // (the view of the camera before may have left this set: it goes away after this one has appeared)
            WallCommands.shared.lookingBack = recorded
            player.replayAs = cam.id.uuidString; player.enhanceFor = cam.id.uuidString
            player.replaySound = pb.rate == 1; hear()
            Players.enlarged = { [weak player] in player }
            if let (url, c) = lib.stream(cam, main: wantHD) { player.play(url, c, askKey: lib.keyAsk(cam, main: wantHD)); pb.join(player) }
            else { player.status = "This camera's login is missing from the Keychain. Remove it and add it again." }
            waitForHD()
            // opened from the Recordings window to play a moment of the recorder's or server's footage
            if let at = LookBackRequest.take(cam.id) { lookWhen = at; speed = 1; carryOnFrom = nil; playRecorded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: LookBackRequest.note)) { _ in
            if let at = LookBackRequest.take(cam.id) { lookWhen = at; speed = 1; carryOnFrom = nil; playRecorded() }
        }
        .onChange(of: player.live) { _, live in if live, recorded { askedAt = Date(); stopWait = false } }      // the recording's clock runs from its first picture
        // a picture stepped to says exactly when it was recorded: the strip and the clock follow it
        .onChange(of: player.stepTime) { _, t in if let t, recorded, pausedAt != nil { pausedAt = Date(timeIntervalSince1970: t) } }
        // the recorder could not be reached at all: the paired server's own recording of this camera is played instead
        .onReceive(player.recorderUnreachable) { request in
            guard request == asked, recorded, pausedAt == nil, fallback == nil, !player.live, let paired = pairedRecording else { return }
            fallback = paired; fuller = false
            startRecordingStream(paired)
        }
        // a recording stopped coming: it is asked for once more from its last picture, and carries on if there is more
        .onReceive(player.stopped) { at in
            guard recorded, pausedAt == nil else { return }
            let from = Date(timeIntervalSince1970: at)
            lookWhen = from; carryOnFrom = from
            playRecorded(afterStop: true)
        }
        // nobody watches a recording on a locked or sleeping Mac: it is held where it is, to be played on afterwards
        .onReceive(EnlargedView.away) { _ in pause(evenWaiting: true) }
        // Played faster than it was recorded, a recording catches up with the present. From there it is the live
        // picture, at the pace things happen: shown as that, not left looking like a recording at speed.
        .task(id: recorded && speed > 1) {
            guard recorded, speed > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if recorded, !stripDragged, speed > 1, pausedAt == nil, player.live, Date().timeIntervalSince(position(at: Date())) < 2.5 { playLive(); return }
            }
        }
        .onChange(of: recorded) { _, on in WallCommands.shared.lookingBack = on }
        .onChange(of: sound) { _, _ in hear() }
        .onChange(of: player.live) { _, _ in hear() }
        .onChange(of: player.hasSound) { _, _ in hear() }
        // the wall's player is not this view's to watch, yet its picture and sound coming or going changes who is heard
        .onReceive(wallChanges) { _ in DispatchQueue.main.async { wallTurn &+= 1; hear() } }
        .onChange(of: pb.live) { _, _ in hear() }
        .onChange(of: recorded) { _, _ in hear() }
        .onChange(of: pb.rate) { _, r in player.replaySound = r == 1 }
        // when an arrow key brings the next camera, its view may already have put its own player here
        .onDisappear {
            // (only while this view's player is still the one in place: the next camera's view may already be looking back)
            player.stop(); if Players.enlarged?() === player { Players.enlarged = nil; WallCommands.shared.lookingBack = false }
            asked += 1                                      // nothing waited for is acted on after this
            // (looked up, never made: the camera may just have been removed, or its wall put away)
            if let w = Players.wall[cam.id], w !== player, w.soundOn { w.soundOn = false }
        }
        #if DEVTOOLS
        .onReceive(NotificationCenter.default.publisher(for: DevTest.playNote)) { n in
            guard let cmd = n.object as? String else { return }
            let p = cmd.split(separator: " ").map(String.init), last = p.count > 1 ? p[1] : ""
            switch p.first ?? "" {
            case "pause": pause()
            case "resume": resume()
            case "speed": setSpeed(Double(last) ?? 1)
            case "step": stepPicture(Int(last) ?? 1)
            case "away": pause(evenWaiting: true)
            case "live": playLive()
            case "back": lookWhen = Date().addingTimeInterval(-(Double(last) ?? 60)); playRecorded()
            default: break
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                print(String(format: "dev: play %@: recorded=%@ paused=%@ speed=%g live=%@ held=%@ at=%.3f shown=%.3f step=%.3f busy=%@ fallback=%@ note=%@ sound=%@ ended=%@ status=%@", cmd, "\(recorded)", "\(pausedAt != nil)", speed, "\(player.live)", "\(player.held)",
                             position(at: Date()).timeIntervalSince1970, player.shownAt ?? 0, player.stepTime ?? 0, "\(player.stepBusy)", "\(fallback != nil)", player.stepNote, player.soundNote, "\(player.ended)", player.status)); fflush(stdout)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DevTest.lookBackNote)) { n in
            if let ago = n.object as? Double { if ago > 0 { lookWhen = Date().addingTimeInterval(-ago); playRecorded() } else { playLive() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) { print("dev: enlarged recorded=\(recorded) live=\(player.live) drawn=\(player.drawn) served=\(player.served) sound=\(player.hasSound) soundNote=\(player.soundNote) ended=\(player.ended) status=\(player.status)"); fflush(stdout) }
        }
        #endif
    }

    /// The small print beside the controls: what the camera is and where it is reached.
    static func about(_ cam: SavedCamera) -> String {
        let what = [cam.maker, cam.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        // a camera reached through a relay has no address of its own worth showing; its recorder's is the useful one
        let place = cam.mainURL == nil ? cam.ip : (cam.nvrHost.map { "recorder " + $0 } ?? "")
        return [what, place].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func playRecorded(afterStop: Bool = false) {
        asked += 1
        startRecordingStream(source, afterStop: afterStop)
    }
    /// `afterStop`: this recording stopped coming, and is asked for once more from its last picture (see
    /// `LivePlayer.stopped`). A paired server that had been playing it in a recorder's place is then not given up
    /// on when it sends no picture: it is asked like any other server.
    private func startRecordingStream(_ from: SavedCamera, afterStop: Bool = false) {
        // until HD or SD has been chosen, the source plays what it would by itself
        let light = !pref.isEmpty && !wantHD && lib.twoRecorded(from)
        guard let (first, c) = lib.lookBack(from, from: lookWhen, main: pref.isEmpty ? nil : !light) else {
            carryOnFrom = nil; stopWait = false
            lookNote = "This camera's recording cannot be asked for that time."
            if afterStop { player.stop() }                      // nothing is coming any more, and nothing will be asked
            return
        }
        lookNote = ""; stopWait = afterStop
        recorded = true; lighter = false; fuller = false; askedAt = Date(); pausedAt = nil
        let direct = first.scheme == "rtsp"
        // a recording the server plays itself is asked for at the speed chosen; anything else plays at its own pace
        let varies = first.path.hasPrefix("/play/") && lib.variableSpeed(from)
        if !varies, speed != 1 { speed = 1 }
        var url = varies ? PlaybackSpeed.url(first, rate: speed) : first
        // Carrying on from a held picture: the server is asked for the moment to the thousandth, and what it sends
        // before that moment is not shown. A server sends the first second of footage at once and the rest at the
        // speed asked for, so the picture would stand still while the stretch before arrives: that is only done when
        // the wait is short. Otherwise the stretch from the complete picture before is played again.
        let carry = carryOnFrom; carryOnFrom = nil
        var showFrom: Double?
        // (A recording that stopped coming is asked for exactly however long that wait: its last picture is on
        // screen, and nothing before it is to be seen again.)
        if varies || afterStop, first.path.hasPrefix("/play/"), let carry, let lead = player.leadIn(to: carry.timeIntervalSince1970),
           afterStop || lead / speed - 1 <= EnlargedView.longestStandstill,
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = (parts.queryItems ?? []).map { $0.name == "t" ? URLQueryItem(name: "t", value: String(format: "%.3f", carry.timeIntervalSince1970)) : $0 }
            if let exact = parts.url { url = exact; showFrom = carry.timeIntervalSince1970 }
        }
        #if DEVTOOLS
        print("dev: playback route=\(direct ? "direct" : (fallback != nil ? "fallback" : "server")) rate=\(speed) exact=\(showFrom != nil) at=\(Int(lookWhen.timeIntervalSince1970))"); fflush(stdout)
        #endif
        player.play(url, c, recorderRequest: direct ? asked : nil, usingFallback: fallback != nil && !afterStop, showFrom: showFrom, afterStop: afterStop)
        // A recorder asked for lighter footage it does not keep sends nothing: after a fair wait its full-quality
        // footage is played, and it is not asked for the lighter again. (A Camdwell server does this itself.)
        guard light, url.scheme == "rtsp" else { return }
        let mine = asked
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak player] in
            guard let player, mine == asked, recorded, pausedAt == nil, fallback == nil, player.drawn == 0, let (full, c) = lib.lookBack(cam, from: lookWhen, main: true) else { return }
            if let host = cam.nvrHost { StreamChoice.noteNoLighter(host) }
            fuller = true
            player.play(full, c, recorderRequest: mine)
        }
    }
    /// Holds the recording at the picture on screen. With no picture yet there is nothing to hold, unless
    /// `evenWaiting`: then what was asked for is let go, to be asked for again when it is played on.
    private func pause(evenWaiting: Bool = false) {
        guard recorded, pausedAt == nil, player.live || (evenWaiting && !player.ended && player.gaveUp.isEmpty) else { return }
        pausedAt = position(at: Date())
        player.hold()
    }
    /// Plays a held recording on from its picture.
    private func resume() {
        guard let p = pausedAt else { return }
        lookWhen = p; carryOnFrom = p
        playRecorded()
    }
    /// Plays the recording slower or faster. Playing, it carries on from where the picture is; held, the speed is
    /// taken up when it plays on.
    private func setSpeed(_ to: Double) {
        let to = PlaybackSpeed.nearest(to)
        guard recorded, canVary, to != speed else { return }
        let at = position(at: Date())
        speed = to
        if pausedAt == nil { lookWhen = at; carryOnFrom = at; playRecorded() }
    }
    /// One picture forward (1) or back (-1) in a recording the server plays itself. A recording that is playing is
    /// held first, at the picture on screen.
    private func stepPicture(_ by: Int) {
        guard recorded, canVary else { return }
        let at = position(at: Date())
        let light = !pref.isEmpty && !wantHD && lib.twoRecorded(source)
        guard let (url, _) = lib.lookBack(source, from: at, main: pref.isEmpty ? nil : !light), url.path.hasPrefix("/play/") else { return }
        if pausedAt == nil { pausedAt = at }
        player.step(by, in: url, at: at.timeIntervalSince1970)
    }
    private func playLive() {
        fallback = nil; pausedAt = nil; speed = 1; carryOnFrom = nil; lookNote = ""
        recorded = false; lighter = false; fuller = false
        if let (url, c) = lib.stream(cam, main: wantHD) { player.play(url, c, askKey: lib.keyAsk(cam, main: wantHD)) }
        waitForHD()
    }
    /// Where in the recorder's footage the picture is at a given moment: the present while live. (The footage's clock
    /// runs from its first picture, see `askedAt`.)
    private func position(at now: Date) -> Date {
        if let p = pausedAt { return p }
        guard recorded else { return now }
        // a recording that has played to its end stays at its last picture
        if player.ended, let t = player.shownAt { return Date(timeIntervalSince1970: t) }
        guard player.live else { return lookWhen }
        // a server's recording says when each of its pictures was recorded: exact at any speed, and when the link is slow
        if let t = player.shownAt { return Date(timeIntervalSince1970: t) }
        return lookWhen.addingTimeInterval(now.timeIntervalSince(askedAt) * (canVary ? speed : 1))
    }
    /// A camera on a slow link may never get a complete full-quality picture through: after a fair wait, show its lighter one.
    private func waitForHD() {
        asked += 1
        let mine = asked
        guard wantHD else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak player] in
            guard let player, mine == asked, !recorded, pb.live, player.drawn == 0, let (url, c) = lib.stream(cam, main: false), url != lib.stream(cam, main: true)?.0 else { return }
            lighter = true
            player.play(url, c)
        }
    }
    /// The HD or SD button: the other stream of what is on screen, a recording from where its picture has got to.
    private func swap() {
        if recorded {
            // (the other stream's complete pictures fall elsewhere: it plays from the one before this moment)
            lookWhen = position(at: Date())
            playRecorded()
        } else if pb.live { playLive() }
    }
}

func gb(_ bytes: Int64) -> String {
    let g = Double(bytes) / 1e9
    return g >= 1000 ? String(format: "%.1f TB", g / 1000) : g >= 10 ? String(format: "%.0f GB", g) : String(format: "%.1f GB", g)
}

/// Where the recording is kept, for how long, and whether it will fit.
struct RecordingSettings: View {
    @ObservedObject private var rec = Recorder.shared
    @AppStorage("record") private var record = true
    @AppStorage("recDays") private var days = 3.0
    @State private var place = Recorder.shared.place
    @State private var perDay: Int64? = Recorder.shared.bytesPerDay()
    @State private var used = Recorder.shared.bytesOnDisk
    @State private var confirm = false
    /// The folder recordings were kept in before the last change of place, while it still holds footage Camdwell no longer looks after.
    @State private var left: String?
    private let tick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private func refresh() { place = rec.place; perDay = rec.bytesPerDay(); used = rec.bytesOnDisk }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.allowsMultipleSelection = false
        p.prompt = "Record Here"
        p.message = "Choose a disk or folder for recordings: this Mac, an external drive, or a network share you have connected in Finder."
        p.directoryURL = URL(fileURLWithPath: "/Volumes")
        if p.runModal() == .OK, let u = p.url {
            let before = place.path
            // the list of disks itself, or a disk that can only be read, is refused here rather than taken and never written to
            let to = Recorder.folder(inside: u)
            do { try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true) } catch {}
            guard FileManager.default.isWritableFile(atPath: to.path) else {
                let a = NSAlert()
                a.messageText = "Camdwell cannot record there"
                a.informativeText = u.path == "/Volumes" ? "Click a disk or a folder in the list first, then Record Here." : "Nothing can be written to \"\(u.lastPathComponent)\". Choose another disk or folder."
                a.runModal(); return
            }
            #if STORE
            do { try PickedFolder.remember(u) } catch { CamdwellApp.report("macOS does not let Camdwell keep using that folder", error); return }
            #endif
            rec.use(folder: Recorder.folder(inside: u))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { refresh(); if place.path != before { left = before } }
        }
    }

    /// The plain-words answer to "will it fit?".
    private var verdict: (String, Color) {
        guard place.available else { return ("This disk is not connected, so nothing is being recorded.", .orange) }
        guard let perDay, perDay > 0 else { return ("Measuring how much your cameras send. An estimate appears after about a minute of recording.", .secondary) }
        let need = Int64(Double(perDay) * days)
        // space the recording may use: what is free now, plus what it already holds, minus what is always left free
        let room = place.freeBytes + used - Recorder.reserve(total: place.totalBytes)
        let line = "Your cameras record about \(gb(perDay)) a day, so \(dayText(days)) needs about \(gb(need)). "
        if room >= need { return (line + "\(place.volume) has room for that (\(gb(place.freeBytes)) free).", .secondary) }
        let fits = max(Double(room) / Double(perDay), 0)
        return (line + "\(place.volume) only has room for about \(fits < 1 ? String(format: "%.0f hours", fits * 24) : String(format: "%.1f days", fits)). Camdwell will keep as much as fits and delete the oldest video first.", .orange)
    }

    private func dayText(_ d: Double) -> String { d == 1 ? "1 day" : "\(Int(d)) days" }

    var body: some View {
        Form {
            Section {
                Toggle("Keep a recording", isOn: $record)
                LabeledContent("Record to") {
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: place.network ? "externaldrive.connected.to.line.below" : place.path.hasPrefix("/Volumes/") ? "externaldrive" : "internaldrive")
                            Text(place.volume).fontWeight(.medium)
                            if !place.available { Text("not connected").foregroundStyle(.orange) }
                        }
                        Text(place.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 260, alignment: .trailing)
                        HStack {
                            Button("Choose…") { choose() }
                            Button("Use This Mac") {
                                let before = place.path
                                rec.use(folder: nil)
                                #if STORE
                                PickedFolder.forget()
                                #endif
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { refresh(); if place.path != before { left = before } }
                            }
                                .disabled(place.path == Recorder.defaultFolder.path)
                        }
                    }
                }
                .disabled(!record)
                Text("If you record somewhere else, the earlier footage stays where it was. Camdwell no longer shows it or clears it away.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let left, left != place.path {
                    Button("Show the Old Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: left)]) }
                }
                Picker("Keep for", selection: $days) {
                    ForEach([1.0, 2, 3, 7, 14, 30, 60, 90], id: \.self) { Text(dayText($0)).tag($0) }
                }
                .disabled(!record)
                if record { Text(verdict.0).font(.callout).foregroundStyle(verdict.1).fixedSize(horizontal: false, vertical: true) }
                LabeledContent("Recorded so far") { Text(gb(used)).monospacedDigit() }
                Button("Delete the Recording…") { confirm = true }.disabled(used == 0)
            } header: { Text("Recording") } footer: {
                Text("The recording lets you look back at what happened. It stays on the disk you choose and is never sent anywhere. Video is stored as the cameras send it, so recording costs almost no processing. For a network share, connect it in Finder first, then choose it here. A drive that is always plugged in is more dependable than a network share. Turning recording on or off takes effect the next time Camdwell starts.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Text("Camera logins are kept in your Mac's Keychain. To add cameras, use Add Cameras in the main window; to rename or remove one, right-click its picture.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .confirmationDialog("Delete everything Camdwell has recorded?", isPresented: $confirm) {
            Button("Delete the Recording", role: .destructive) { rec.wipe(); Detection.shared.wipe(); refresh() }
        } message: { Text("This cannot be undone. Live pictures are not affected.") }
        .onAppear { refresh() }
        .onReceive(tick) { _ in refresh() }
    }
}

struct GeneralSettings: View {
    @ObservedObject var lib: Library
    @AppStorage("keepAwake") private var keepAwake = true
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var note = ""

    var body: some View {
        Form {
            Section {
                Toggle("Open Camdwell when I log in", isOn: Binding(get: { atLogin }, set: { on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; note = "" }
                    catch { note = "macOS would not change this: \(error.localizedDescription)" }
                    atLogin = SMAppService.mainApp.status == .enabled
                }))
                Toggle("Keep this Mac awake while recording", isOn: $keepAwake)
                if !note.isEmpty { Text(note).font(.callout).foregroundStyle(.orange) }
            } footer: {
                Text("Camdwell records and shows your cameras only while it is open and the Mac is awake. With both switches on, a Mac that stays plugged in looks after your cameras by itself. The screen can still turn off, and a laptop still sleeps when its lid is closed.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            #if STORE
            StoreGeneral(lib: lib)
            #endif
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }
}

struct SettingsView: View {
    @ObservedObject var remote: RemoteAccess
    @ObservedObject var lib: Library
    var body: some View {
        TabView {
            GeneralSettings(lib: lib).tabItem { Label("General", systemImage: "gearshape") }
            MonitorSettings(lib: lib).tabItem { Label("Monitor", systemImage: "display") }
            RecordingSettings().tabItem { Label("Recording", systemImage: "record.circle") }
            DetectionSettings().tabItem { Label("Detection", systemImage: "figure.walk.motion") }
            RemoteSettings(remote: remote).tabItem { Label("Remote Access", systemImage: "globe") }
            ServerSettings(lib: lib).tabItem { Label("Camdwell Server", systemImage: "server.rack") }
            #if STORE
            PlusPanel().tabItem { Label("Camdwell Plus", systemImage: "rectangle.grid.3x2.fill") }
            #endif
        }
        #if STORE
        .frame(width: 660, height: 680)          // (one tab more than the copy from the website)
        #else
        .frame(width: 540, height: 640)          // one size for every tab, tall enough that nothing is cut off
        #endif
    }
}

#if DEVTOOLS
/// Unattended runs used while developing: `--dev-setup <Homestead PTZ key> --dev-only ip,ip` walks the setup flow with a login
/// taken from the Homestead app's config; `--dev-report <file> --dev-after <seconds>` writes how every tile is doing and quits.
enum DevTest {
    static weak var remote: RemoteAccess?

    /// Exercises the remote-viewing page on this Mac only (nothing is opened to the network): a wrong passcode must be
    /// refused, the right one accepted, and a signed-in visitor must get the camera list and a JPEG of each camera.
    static func webCheck(base given: String? = nil, _ done: @escaping ([String: Any]) -> Void) {
        guard let remote else { done(["error": "no remote object"]); return }
        if given == nil { remote.server.start(lan: false) }
        let base = given ?? "http://127.0.0.1:\(WebServer.port)"
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil; cfg.httpShouldSetCookies = false
        final class NoRedirect: NSObject, URLSessionTaskDelegate {
            func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
        }
        let session = URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
        var out = [String: Any]()
        func call(_ path: String, post: String? = nil, cookie: String? = nil, _ then: @escaping (Int, Data, String?) -> Void) {
            var r = URLRequest(url: URL(string: base + path)!)
            if let post { r.httpMethod = "POST"; r.httpBody = Data(post.utf8) }
            if let cookie { r.setValue(cookie, forHTTPHeaderField: "Cookie") }
            session.dataTask(with: r) { d, resp, _ in
                let h = resp as? HTTPURLResponse
                then(h?.statusCode ?? 0, d ?? Data(), h?.value(forHTTPHeaderField: "Set-Cookie"))
            }.resume()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            call("/api/cameras") { code, _, _ in
                out["withoutSigningIn"] = code
                call("/login", post: "passcode=wrong-wrong-wrong") { code, _, _ in
                    out["wrongPasscode"] = code
                    let pass = DispatchQueue.main.sync { remote.passcode }
                    call("/login", post: "passcode=" + pass) { code, _, set in
                        out["rightPasscode"] = code
                        let cookie = set.flatMap { $0.split(separator: ";").first.map(String.init) }
                        out["cookieIsHttpOnly"] = set?.contains("HttpOnly") ?? false
                        call("/api/cameras", cookie: cookie) { code, data, _ in
                            let cams = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]] ?? []
                            out["camerasListed"] = cams.count
                            var sizes = [Int](), left = cams.count
                            if cams.isEmpty { DispatchQueue.main.async { remote.server.stop(); done(out) }; return }
                            for c in cams {
                                call("/snap/\(c["id"] ?? "").jpg", cookie: cookie) { code, data, _ in
                                    DispatchQueue.main.async {
                                        sizes.append(code == 200 && data.starts(with: [0xff, 0xd8]) ? data.count : -code)
                                        left -= 1
                                        if left == 0 { out["jpegBytes"] = sizes; if !remote.enabled { remote.server.stop() }; done(out) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    static let lookBackNote = Notification.Name("devLookBack")

    static let playNote = Notification.Name("camdwellDevPlay")
    static let eventsNote = Notification.Name("camdwellDevEvents")
    static let recordingsNote = Notification.Name("devRecordings")
    static let clipNote = Notification.Name("devClip")
    static func arg(_ n: String) -> String? {
        let a = CommandLine.arguments
        return a.firstIndex(of: n).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
    }

    static func start(lib: Library, setup: SetupModel, playback: Playback, closeSetup: @escaping () -> Void) {
        let args = CommandLine.arguments
        if args.contains("--dev-reset") { lib.removeAll() }
        #if STORE
        // `--dev-plus locked|unlocked`: pretends the purchase is on sale and not bought, or bought. `--dev-demo`: adds the
        // demonstration cameras. `--dev-import <file>`: brings in a camera list. `--dev-buy`: opens the purchase window.
        // `--dev-plus-later <seconds>`: buys it (in pretence) that long after launch.
        if let p = arg("--dev-plus") { DispatchQueue.main.async { Plus.pretend = p; Plus.shared.objectWillChange.send() } }
        if let t = arg("--dev-plus-later").flatMap({ Double($0) }) { DispatchQueue.main.asyncAfter(deadline: .now() + t) { Plus.pretend = "unlocked"; Plus.shared.objectWillChange.send() } }
        if args.contains("--dev-buy") { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { WallCommands.shared.buying = true } }
        if args.contains("--dev-demo") { lib.addDemo() }
        #endif
        // `--dev-remote-off`: switches remote viewing off again
        if args.contains("--dev-remote-off") { DispatchQueue.main.async { DevTest.remote?.enabled = false } }
        // `--dev-save-panel <file.mp4>`: saves that clip where the save panel says, as Save Clip does with one it has fetched
        if let f = arg("--dev-save-panel") { DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dev.mp4"), panel = NSSavePanel()
            panel.allowedContentTypes = [.mpeg4Movie]; panel.nameFieldStringValue = "claude-clip.mp4"
            try? FileManager.default.removeItem(at: tmp)
            do {
                try FileManager.default.copyItem(at: URL(fileURLWithPath: f), to: tmp)
                guard panel.runModal() == .OK, let u = panel.url else { print("dev: save cancelled"); fflush(stdout); return }
                try VaultCursor.saveExport(tmp, mime: "video/mp4", to: u)
                print("dev: saved \(u.path)")
            } catch { print("dev: save failed \(error)") }
            fflush(stdout)
        } }
        if let f = arg("--dev-import"), let d = FileManager.default.contents(atPath: f) { let r = lib.importList(d); print("dev: import added \(r?.added ?? -1) left out \(r?.skipped ?? -1)"); fflush(stdout) }
        // `--dev-sound`: the enlarged view's sound is switched on, decoded and played, but at no volume
        if args.contains("--dev-sound") { SoundPlayer.silent = true; UserDefaults.standard.set(true, forKey: "sound") }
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
        // `--dev-setup-relay http://host:1984 --dev-net 192.168.1.`: signs in to each camera found on the network with the login a
        // go2rtc relay already holds for that camera's address. Logins are read and used here and never printed.
        if let relay = arg("--dev-setup-relay"), let cfg = URL(string: relay + "/api/config").flatMap({ try? String(contentsOf: $0, encoding: .utf8) }) {
            let net = arg("--dev-net") ?? ""
            var logins = [String: Credentials]()
            for raw in cfg.components(separatedBy: .whitespacesAndNewlines) {
                guard let r = raw.range(of: "rtsp://") else { continue }
                let text = String(raw[r.lowerBound...]).components(separatedBy: "#")[0]
                guard let c = URLComponents(string: text), let host = c.host, host.hasPrefix(net), let u = c.user, !u.isEmpty, logins[host] == nil else { continue }
                logins[host] = Credentials(user: u.removingPercentEncoding ?? u, password: (c.password ?? "").removingPercentEncoding ?? "")
            }
            print("dev: the relay holds logins for \(logins.count) addresses"); fflush(stdout)
            setup.scan {
                let rows = setup.rows.filter { logins[$0.device.ip] != nil }
                print("dev: scan found \(setup.rows.count) devices, \(rows.count) of them with a login in the relay"); fflush(stdout)
                DispatchQueue.global(qos: .userInitiated).async {
                    var added = 0
                    for r in rows {
                        guard let c = logins[r.device.ip] else { continue }
                        switch CameraLogin.login(r.device, c) {
                        case .ok(let det):
                            DispatchQueue.main.sync { if lib.add(r.device, det, c) { added += det.channels.count } }
                            print("dev: \(r.device.ip) signed in, \(det.channels.count) picture(s)")
                        case .wrongPassword: print("dev: \(r.device.ip) refused the login")
                        case .noVideo(let why): print("dev: \(r.device.ip) no video: \(why)")
                        case .unreachable: print("dev: \(r.device.ip) did not answer")
                        }
                        fflush(stdout)
                    }
                    DispatchQueue.main.async { print("dev: \(added) pictures added"); fflush(stdout); closeSetup(); if args.contains("--dev-quit") { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) } } }
                }
            }
        }
        // `--dev-tunnel <file>`: switches remote viewing on through a Cloudflare quick link (fetching Cloudflare's connector if it
        // is not there yet), runs the passcode checks against the public address from this Mac, switches it off again and quits.
        if let path = arg("--dev-tunnel") { DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard let remote = DevTest.remote else { print("dev: no remote object"); exit(2) }
            let was = (remote.enabled, remote.way)
            var out = [String: Any]()
            func finish() {
                remote.enabled = was.0; remote.way = was.1
                try? (try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]))?.write(to: URL(fileURLWithPath: path))
                print("dev: tunnel test written"); fflush(stdout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                remote.way = .quick; remote.enabled = true
                var waited = 0, asked = false
                Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
                    waited += 2
                    switch remote.state {
                    #if !STORE
                    case .needsConnector: if !asked { asked = true; out["connectorDownloaded"] = true; remote.downloadConnector() }
                    #endif
                    case .on(let url) where url.hasPrefix("https://"):
                        t.invalidate()
                        out["address"] = url.replacingOccurrences(of: #"//[a-z0-9-]+\."#, with: "//<random>.", options: .regularExpression)
                        out["secondsToStart"] = waited
                        // a new public address takes a few seconds to answer everywhere
                        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { webCheck(base: url) { web in DispatchQueue.main.async { out["checks"] = web; finish() } } }
                    case .failed(let why): t.invalidate(); out["failed"] = why; finish()
                    default: if waited > 150 { t.invalidate(); out["failed"] = "no public address after 150 s (state \(remote.state))"; finish() }
                    }
                }
            }
        } }
        // `--dev-wall <name>`: shows that wall. `--dev-lookback-ui <seconds ago>`: with `--dev-enlarge`, presses the enlarged
        // view's look-back controls 12 s after launch (0 = the Live button), then says what is on screen.
        if let w = arg("--dev-wall") { lib.show(wall: w) }
        // `--dev-server <address>`: connects to that Camdwell server as Settings, Camdwell Server does, with the password
        // in the environment variable CAMDWELL_DEV_SERVER_PASSWORD (never on the command line), and says what happened
        if let base = arg("--dev-server") {
            let pw = ProcessInfo.processInfo.environment["CAMDWELL_DEV_SERVER_PASSWORD"] ?? ""
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2) {
                let said = lib.connect(server: ServerAccount(base: ServerLink.tidy(base), password: pw, accessID: nil, accessSecret: nil))
                print("dev: server ok=\(said.ok) \(said.text)"); fflush(stdout)
            }
        }
        // `--dev-monitor <turn seconds>`: switches monitor mode on with the walls taking turns that often (it says what it does).
        // `--dev-monitor-night`: with it, a night that has begun, so the wall darkens a minute after the last move of the pointer.
        // `--dev-monitor-off` switches it off again.
        if let turn = arg("--dev-monitor").flatMap({ Int($0) }) {
            let d = UserDefaults.standard
            d.set(true, forKey: "monitorMode"); d.set(turn, forKey: "monitorTurn")
            let night = args.contains("--dev-monitor-night"), m = MonitorMode.minute(Date())
            d.set(night, forKey: "monitorDim"); d.set((m + 1439) % 1440, forKey: "monitorDimFrom"); d.set((m + 30) % 1440, forKey: "monitorDimTo")
            Monitor.shared.settingsChanged()
        }
        if args.contains("--dev-monitor-off") { UserDefaults.standard.set(false, forKey: "monitorMode"); Monitor.shared.settingsChanged() }
        // `--dev-float <camera name>`: floats that camera 8 s after launch (it says how it is doing 10 s later).
        // `--dev-float-close <seconds>`: takes it down again that long after launch.
        if let name = arg("--dev-float") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                if let c = lib.cameras.first(where: { $0.name == name }) { FloatWindow.shared.show(c, lib: lib) } else { print("dev: float no camera \(name)"); fflush(stdout) }
            }
            if let t = arg("--dev-float-close").flatMap({ Double($0) }) { DispatchQueue.main.asyncAfter(deadline: .now() + t) { FloatWindow.shared.close() } }
        }
        // `--dev-clip <file>`: with `--dev-enlarge` and `--dev-lookback-ui`, marks twenty seconds from where the recording
        // is 24 s after launch and saves them to that file, as Start Here, End Here and Save Clip do.
        if let path = arg("--dev-clip") { DispatchQueue.main.asyncAfter(deadline: .now() + 24) { NotificationCenter.default.post(name: clipNote, object: path) } }
        // `--dev-widget <camera name>`: that camera is treated as having a widget, so its picture is kept (it says so).
        // `--dev-link-file <file>`: writes the address a click on each camera's widget opens, by camera name, so that a
        // test can send one to this copy. `--dev-link-says <seconds>`: says then which camera is open large.
        if let path = arg("--dev-link-file") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                let links = Dictionary(lib.cameras.map { ($0.name, WidgetShelf.link($0.id.uuidString).absoluteString) }, uniquingKeysWith: { a, _ in a })
                try? JSONSerialization.data(withJSONObject: links).write(to: URL(fileURLWithPath: path))
            }
        }
        if let after = arg("--dev-link-says").flatMap({ Double($0) }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0) { print("dev: link opened \(WallCommands.shared.open?.name ?? "nothing") on wall \(lib.wall)"); fflush(stdout) }
            }
        }
        // `--dev-events <seconds>`: opens the Events window that long after launch (it says what it listed).
        // `--dev-events-open`: with it, clicks the newest of a server's events four seconds after they are listed.
        if let at = arg("--dev-events").flatMap({ Double($0) }) { DispatchQueue.main.asyncAfter(deadline: .now() + at) { NotificationCenter.default.post(name: eventsNote, object: nil) } }
        // `--dev-recordings`: opens the Recordings window (it says what it listed)
        if args.contains("--dev-recordings") { DispatchQueue.main.asyncAfter(deadline: .now() + 10) { NotificationCenter.default.post(name: recordingsNote, object: nil) } }
        if let ago = arg("--dev-lookback-ui").flatMap({ Double($0) }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { NotificationCenter.default.post(name: lookBackNote, object: ago) }
        }
        // `--dev-play "30:speed 2;40:pause;42:step 1;50:resume"`: with `--dev-lookback-ui`, works the recording's
        // controls that many seconds after launch (pause, resume, speed <n>, step <n>, away, live, back <seconds>)
        // and says each time where the recording stands.
        for part in (arg("--dev-play") ?? "").split(separator: ";") {
            let bits = part.split(separator: ":", maxSplits: 1).map(String.init)
            guard bits.count == 2, let at = Double(bits[0]) else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { NotificationCenter.default.post(name: playNote, object: bits[1]) }
        }
        // `--dev-lookback`: plays ~2 minutes ago from the first camera that has a recorder, and reports whether footage decoded
        if args.contains("--dev-lookback") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let want = arg("--dev-lookback-host")
                guard let cam = lib.cameras.first(where: { lib.canLookBack($0) && (want == nil || $0.nvrHost == want) }),
                      let (url, c) = lib.lookBack(cam, from: Date().addingTimeInterval(-120)) else { print("dev: no look-back camera"); fflush(stdout); exit(2) }
                let pl = LivePlayer()
                print("dev: look-back \(cam.name) via \(url.host ?? "?") path \(url.path)"); fflush(stdout)
                pl.play(url, c)
                DispatchQueue.main.asyncAfter(deadline: .now() + 14) { print("dev: look-back drawn=\(pl.drawn) live=\(pl.live) status=\(pl.status)"); fflush(stdout); exit(0) }
            }
        }
        // `--dev-nvr-logins <file>`: stores recorder logins in the Keychain, from a JSON file {"host":{"user":..,"pass":..}}, for look-back
        if let path = arg("--dev-nvr-logins"), let d = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let m = try? JSONDecoder().decode([String: [String: String]].self, from: d) {
            var n = 0
            for (host, cr) in m { if lib.saveNVRLogin(host: host, user: cr["user"] ?? "", password: cr["pass"] ?? "") { n += 1 } }
            print("dev: stored \(n) recorder logins"); fflush(stdout)
        }
        // `--dev-ptz-homestead`: gives each relayed camera that the Homestead app can turn (its config names them by relay stream)
        // the same turn-and-zoom address and login here. Each camera is asked once; logins are read and used, never printed.
        if args.contains("--dev-ptz-homestead"),
           let d = try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Homestead/config.json")),
           let cfg = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let ptz = cfg["ptz"] as? [String: [String: Any]] {
            DispatchQueue.global(qos: .userInitiated).async {
                for (key, e) in ptz.sorted(by: { $0.key < $1.key }) {
                    guard let host = e["host"] as? String, let u = e["user"] as? String, let pw = e["pass"] as? String,
                          let cam = DispatchQueue.main.sync(execute: { lib.cameras.first { $0.mainURL?.hasSuffix("/" + key) == true } }) else { continue }
                    let r = lib.setUpPTZ(cam, address: host, user: u, password: pw)
                    print("dev: ptz \(cam.name) at \(host): \(r)"); fflush(stdout)
                }
                print("dev: ptz done"); fflush(stdout)
            }
        }
        // `--dev-remove-ip a.b.c.d`: removes every picture of one device
        if let ip = arg("--dev-remove-ip") { for c in lib.cameras where c.ip == ip { lib.remove(c) }; print("dev: removed \(ip)"); fflush(stdout) }
        // `--dev-move real fake`: pretends a camera's address was `fake` all along, to test finding it again at `real` by its hardware address
        if let real = arg("--dev-move"), let i = args.firstIndex(of: "--dev-move"), i + 2 < args.count {
            let fake = args[i + 2]
            print("dev: move \(real) -> \(fake): \(lib.pretendMoved(from: real, to: fake))"); fflush(stdout)
        }
        // `--dev-add-urls rtsp://a,rtsp://b`: adds streams by address (no login), as one device with several pictures
        if let list = arg("--dev-add-urls") {
            let urls = list.split(separator: ",").map(String.init)
            if let host = URL(string: urls.first ?? "")?.host {
                let channels: [[String: Any]] = urls.enumerated().map { i, u in
                    let st: [String: Any] = ["name": "s\(i)", "codec": "H264", "width": 1280, "height": 720, "url": u, "source": "\(i)"]
                    return ["source": "\(i)", "main": st, "sub": st, "all": [st]]
                }
                let o: [String: Any] = ["channels": channels, "via": "test"]
                if let d = try? JSONSerialization.data(withJSONObject: o), let det = try? JSONDecoder().decode(CameraDetails.self, from: d) {
                    lib.add(FoundDevice(ip: host, rtspPort: 8554), det, Credentials(user: "", password: "", allowPlain: true))
                    print("dev: added \(urls.count) streams"); fflush(stdout)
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
                                         "framesBeforeLookBack": before[c.id] ?? 0, "recordedFramesShown": replayed[c.id] ?? 0, "status": p?.status ?? "no tile",
                                         "hasSound": p?.hasSound ?? false, "mac": c.mac ?? "",
                                         "events": Detection.shared.events.list(from: 0, to: .greatestFiniteMagnitude, camera: c.id.uuidString).map { ["start": $0.start, "seconds": $0.end - $0.start, "labels": $0.labels, "picture": $0.hasPicture] as [String: Any] }])
                        }
                        let pl = Recorder.shared.place
                        let out: [String: Any] = ["cameras": rows, "recordingBytes": Recorder.shared.bytesOnDisk, "lookBackEndedEarly": wasLive,
                                                  "soundFramesPlayed": SoundPlayer.played, "soundFiles": ((try? FileManager.default.subpathsOfDirectory(atPath: pl.path)) ?? []).filter { $0.hasSuffix(".aud") }.count,
                                                  "recAvailable": Recorder.shared.available, "recNotice": Recorder.shared.notice, "recPath": pl.path,
                                                  "recVolume": pl.volume, "recFreeGB": Double(pl.freeBytes) / 1e9, "perDayGB": Double(Recorder.shared.bytesPerDay() ?? -1) / 1e9]
                        func finish(_ out: [String: Any]) {
                            if args.contains("--dev-sound") { UserDefaults.standard.set(false, forKey: "sound") }
                            let data = (try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])) ?? Data()
                            try? data.write(to: URL(fileURLWithPath: path))
                            print("dev: report written"); fflush(stdout)
                            if !args.contains("--dev-stay") { exit(0) }
                        }
                        if args.contains("--dev-web") { webCheck { web in var o = out; o["web"] = web; finish(o) } } else { finish(out) }
                    }
                }
            }
        }
    }
}
#endif

extension View {
    /// A panel that opens over a picture: dark and solid like the wall. Left to itself it is pale glass on a Mac set to Light,
    /// with the wall's white words on it. The backing reaches past the edge so the arrow is filled too.
    func darkPanel() -> some View {
        foregroundStyle(.primary).background(Color(white: 0.13).padding(-80)).preferredColorScheme(.dark)
    }
}
