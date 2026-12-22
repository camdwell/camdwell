import SwiftUI
import StoreKit
import CamKit

extension Color {
    /// The accent: links, switches and words on the dark screens. Light enough to read on the grey glass of a toolbar button (4.7 to 1).
    static let camdwellTint = Color(red: 0.47, green: 0.66, blue: 1.0)
    /// The accent as a filled background, deep enough for white words and symbols on it (5.5 to 1; the light accent gives 2.6).
    static let solidTint = Color(red: 0.16, green: 0.38, blue: 0.86)
    /// The red of a Remove button in a list, light enough to read on a dark row (5.2 to 1; the system's red gives 4.1).
    static let readableRed = Color(red: 1.0, green: 0.45, blue: 0.42)
}

@main
struct CamdwellApp: App {
    @StateObject private var lib = Library()
    @StateObject private var setup = SetupModel()
    @StateObject private var gate = Gate.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("keepAwake") private var keepAwake = true
    @AppStorage("lockOnOpen") private var lockOnOpen = false
    /// Monitor mode keeps the screen on whatever Keep the Screen On says.
    @AppStorage("monitorMode") private var monitor = false
    /// The opening screen is shown once, when the app starts; not each time it comes back to the front.
    @State private var opening = true

    init() {
        CamdwellApp.sweepTemporaryFiles()
        Plus.shared.start()         // from the first moment: a purchase begun in the App Store may be what opened the app
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(lib).environmentObject(setup)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification).receive(on: DispatchQueue.main)) { _ in
                    // Stop live camera playback when the device locks, including a floating picture-in-picture stream.
                    Away.locked()
                }
                .overlay { if opening { SplashScreen { opening = false } } }
                .lockCovered()
                .preferredColorScheme(.dark)
                .tint(Color.camdwellTint)
        }
        .onChange(of: phase) { _, now in
            // with the lock switched on, leaving the app locks it; coming back asks for Face ID, Touch ID or the passcode
            if now == .background, lockOnOpen { gate.locked = true }
            if now == .active, lockOnOpen, gate.locked { gate.unlock() }
            // Away from the front every picture lets go of its camera, except one floating in its own window.
            // (first, while they still have them, the pictures for the Home Screen widgets are taken)
            if now == .background { WidgetFeed.shared.left(); Away.left() }
            if now == .active { WidgetFeed.shared.sync() }
            if now == .active { Away.back() }
            // iOS cuts an app's connections while it is in the background: ask every picture on screen again on return
            if now == .active { for p in Players.wall.values { p.wake() }; Players.enlarged?()?.wake() }
            // a camera wall is watched, not touched: the screen stays on while Camdwell is in front, unless switched off in Settings
            UIApplication.shared.isIdleTimerDisabled = (keepAwake || monitor) && now == .active
        }
        .onChange(of: keepAwake) { _, on in UIApplication.shared.isIdleTimerDisabled = (on || monitor) && phase == .active }
        .onChange(of: monitor) { _, on in UIApplication.shared.isIdleTimerDisabled = (on || keepAwake) && phase == .active }
    }

    /// Snapshots and videos made for sharing are kept in the temporary folder; those more than a day old are cleared out.
    private static func sweepTemporaryFiles() {
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default, dir = fm.temporaryDirectory
            for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                guard ["jpg", "mp4", "mov"].contains(u.pathExtension.lowercased()) else { continue }
                let when = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                if Date().timeIntervalSince(when) > 86_400 { try? fm.removeItem(at: u) }
            }
        }
    }
}

enum Panel: String, Identifiable { case find, stream, settings, events; var id: String { rawValue } }

struct RootView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var setup: SetupModel
    @Environment(\.horizontalSizeClass) private var width
    @ObservedObject private var router = Router.shared
    @State private var panel: Panel?
    @State private var enlarged: SavedCamera?
    /// An event card can open the large view at the event's start time.
    @State private var playbackStart: Date?
    /// Goes up when the enlarged view closes, so tiles take their video layers back.
    @State private var tick = 0
    @State private var renamingWall = false
    @State private var text = ""
    /// The camera last shown large, so closing it can count as a time Camdwell was used.
    @State private var lastLarge: SavedCamera?
    @Environment(\.requestReview) private var requestReview
    /// Monitor mode: takes the buttons away while the wall is only being watched.
    @ObservedObject private var watch = Monitor.shared
    /// A purchase begun in the App Store opens the purchase screen here, once the lock is open.
    @ObservedObject private var plus = Plus.shared
    @ObservedObject private var gate = Gate.shared
    @AppStorage("lockOnOpen") private var lockOnOpen = false
    @AppStorage("monitorMode") private var monitor = false
    @State private var buying = false
    /// Such a purchase is waiting for what is open to close.
    @State private var purchaseWaits = false

    @AppStorage("tilesAcross") private var across = 0
    /// A phone's screen is too narrow for more than four tiles side by side to be read.
    private var mostAcross: Int { width == .compact ? 4 : 6 }

    var body: some View {
        NavigationStack {
            Group {
                if lib.cameras.isEmpty { WelcomeView(panel: $panel) }
                else { WallScreen(enlarged: $enlarged, tick: tick, mostAcross: mostAcross) }
            }
            .background(Color.black)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(watch.hidden ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if !lib.cameras.isEmpty {
                        Menu {
                            ForEach(lib.walls, id: \.self) { w in
                                Button { lib.show(wall: w) } label: { if w == lib.wall { Label(w, systemImage: "checkmark") } else { Text(w) } }
                            }
                            Divider()
                            Button { panel = .events } label: { Label("Recent Events", systemImage: "photo.on.rectangle.angled") }
                            if lib.wall != "Home" {
                                Button { text = lib.wall; renamingWall = true } label: { Label("Rename This Wall…", systemImage: "pencil") }
                            }
                            // a wall is there for as long as it has a camera on it, so a new one starts with a camera
                            Button("For a new wall, touch and hold a camera and choose Move to Another Wall.") {}.disabled(true)
                        } label: {
                            HStack(spacing: 5) { Text(lib.wall).font(.headline).lineLimit(1); Image(systemName: "chevron.down").font(.caption.weight(.bold)) }
                                .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6).background(.white.opacity(0.12), in: .capsule)
                        }
                        .accessibilityLabel("Wall: \(lib.wall). Choose another wall or open recent events")
                    } else { Text("Camdwell").font(.headline) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Tiles Across", selection: $across) {
                            Text("Automatic").tag(0)
                            ForEach(Array(1...mostAcross), id: \.self) { n in Text("\(n) Across").tag(n) }
                        }
                    } label: { Image(systemName: "square.grid.2x2") }
                    .accessibilityLabel("How many tiles across")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { panel = .find } label: { Label("Find Cameras on This Network", systemImage: "dot.radiowaves.left.and.right") }.keyboardShortcut("f")
                        Button { panel = .stream } label: { Label("Add a Stream by Address", systemImage: "link") }.keyboardShortcut("n")
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add cameras")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { panel = .settings } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings").keyboardShortcut(",")
                }
            }
        }
        .statusBarHidden(watch.hidden)
        .persistentSystemOverlays(watch.hidden ? .hidden : .automatic)
        .sheet(item: $panel, onDismiss: showPurchase) { p in
            switch p {
            case .find: FindScreen(model: setup).lockCovered()
            case .stream: AddStreamScreen().lockCovered()
            case .settings: SettingsScreen().lockCovered()
            case .events: EventsBrowser(open: { cam, at in
                playbackStart = at
                panel = nil
                enlarged = cam
            }).environmentObject(lib).lockCovered()
            }
        }
        .fullScreenCover(item: $enlarged, onDismiss: { tick += 1; playbackStart = nil; maybeAskForRating(); showPurchase() }) { cam in
            EnlargedPager(cam: lib.cameras.first { $0.id == cam.id } ?? cam, startAt: playbackStart)
        }
        .sheet(isPresented: $buying) { PlusScreen().lockCovered() }
        .onChange(of: plus.asked) { _, _ in takePurchase() }
        .onChange(of: gate.locked) { _, _ in takePurchase() }
        .alert("Rename this wall", isPresented: $renamingWall) {
            TextField("Wall name", text: $text)
            Button("Rename") { lib.renameWall(lib.wall, to: text) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Giving it the name of another wall joins the two.") }
        // Siri and Shortcuts: "open a wall", "show a camera"
        .onChange(of: enlarged) { _, c in if let c { lastLarge = c } }
        // a tap on a camera's Home Screen widget
        .onOpenURL { url in if let id = WidgetShelf.camera(from: url) { router.camera = id } }
        .onChange(of: router.wall) { _, _ in takeRoute() }
        .onChange(of: router.camera) { _, _ in takeRoute() }
        // monitor mode leaves the wall as it is while something is open over it, and gives each wall its full turn
        .onChange(of: panel != nil || enlarged != nil || renamingWall || buying) { _, busy in watch.rootBusy = busy }
        .onChange(of: lib.wall) { _, _ in watch.wallChanged() }
        .onAppear {
            Monitor.shared.start(lib: lib)
            takeRoute()          // a request that came before this view was there (the app was started by it) has no change to wait for
            takePurchase()
            WidgetFeed.shared.start(lib: lib)
            RootView.syncServers(lib)
            #if DEVTOOLS
            DevTest.start(lib: lib, setup: setup, panel: { panel = $0 }, enlarge: { enlarged = $0 })
            #endif
        }
    }

    /// Does what Siri or Shortcuts asked for: opens a wall, or shows a camera large. A panel or large view that is open
    /// is closed first, and the camera is shown on the next turn of the run loop, once that has gone.
    private func takeRoute() {
        if let w = router.wall {
            router.wall = nil; panel = nil; enlarged = nil; buying = false
            if lib.walls.contains(w) { lib.show(wall: w) }
        }
        if let id = router.camera {
            router.camera = nil
            let busy = panel != nil || enlarged != nil || buying
            panel = nil; enlarged = nil; buying = false
            guard let cam = lib.cameras.first(where: { $0.id == id }) else { return }
            lib.show(wall: lib.group(of: cam))
            guard Plus.shared.open || !lib.beyondFree(cam, free: Plus.freeCameras) else { return }
            if busy { DispatchQueue.main.async { enlarged = cam } } else { enlarged = cam }
        }
    }

    /// A purchase was begun on Camdwell's page in the App Store: the purchase screen opens and carries it on. Not over
    /// the lock, and what is open is closed first. (A purchase screen that is open already carries it on by itself; a
    /// question open on the wall is waited for.)
    private func takePurchase() {
        guard plus.asked, plus.screens == 0, !buying, !(lockOnOpen && gate.locked) else { return }
        if watch.wallBusy { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { takePurchase() }; return }
        let open = panel != nil || enlarged != nil || renamingWall
        purchaseWaits = true
        panel = nil; enlarged = nil; renamingWall = false
        // shown when what was open has gone (its onDismiss); the wait is for a question, which does not say so
        if open { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { showPurchase() } } else { showPurchase() }
    }

    private func showPurchase() {
        guard purchaseWaits else { return }
        purchaseWaits = false
        if plus.asked, plus.screens == 0, panel == nil, enlarged == nil, !(lockOnOpen && gate.locked) { buying = true }
    }

    /// After one of the person's own cameras was watched large, asks for an App Store rating when ReviewAsk says it is
    /// the moment: a few different days of use, once per version, months apart, and not soon after something was saved.
    /// Demonstration cameras do not count.
    private func maybeAskForRating() {
        guard let cam = lastLarge, !Library.isDemo(cam) else { return }
        lastLarge = nil
        #if DEVTOOLS
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--dev") }) { return }
        #endif
        // a moment after the wall is back, not while the large view is still closing; and by then nothing else may be open
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { askForRating() }
    }

    private func askForRating() {
        let hold = PhotoShelf.savedAt.map { Date().timeIntervalSince($0) < ReviewAsk.quietAfterSaving } ?? false
            || panel != nil || enlarged != nil || buying || renamingWall || watch.wallBusy || monitor || (lockOnOpen && gate.locked)
            || UIApplication.shared.applicationState != .active
        let key = "reviewAsk"
        var ask = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ReviewAsk.self, from: $0) } ?? ReviewAsk()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let now = ask.watched(day: ReviewAsk.day(Date()), version: version, hold: hold)
        if let d = try? JSONEncoder().encode(ask) { UserDefaults.standard.set(d, forKey: key) }
        if now { requestReview() }
    }

    /// The walls are brought into step with each server: new cameras, removed ones, changed names.
    static func syncServers(_ lib: Library) { lib.syncServers() }
}

struct WelcomeView: View {
    @EnvironmentObject var lib: Library
    @Binding var panel: Panel?
    var body: some View {
        // scrolls when the text is set very large or the screen is small, and sits in the middle otherwise
        GeometryReader { g in ScrollView { VStack(spacing: 16) {
            Spacer(minLength: 0)
            Image(systemName: "video.fill").font(.system(size: 52)).foregroundStyle(.tint).accessibilityHidden(true)
            Text("Welcome to Camdwell").font(.title.weight(.semibold))
            Text("Camdwell finds the cameras on your network and shows them all on one screen. It talks only to your cameras, and to your own Camdwell server if you set one up.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            Button { panel = .find } label: { Text("Find My Cameras").frame(maxWidth: 260) }.buttonStyle(.borderedProminent).tint(Color.solidTint).controlSize(.large)
            Button { panel = .stream } label: { Text("Add a Stream by Address").frame(minHeight: 44) }
            Button { lib.addDemo() } label: { Text("Try the Demonstration Cameras").frame(minHeight: 44) }
            Text("Your device will ask to let Camdwell find devices on your local network. Choose Allow, or it cannot see your cameras.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Spacer(minLength: 0)
            Text("Have Camdwell on a Mac already? Its camera list can be brought in under Settings.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24).frame(maxWidth: .infinity, minHeight: g.size.height) } }
    }
}

// MARK: the wall

struct WallScreen: View {
    @EnvironmentObject var lib: Library
    @Binding var enlarged: SavedCamera?
    let tick: Int
    var mostAcross = 6
    @State private var renaming: SavedCamera?
    @State private var moving: SavedCamera?
    @State private var removing: SavedCamera?
    /// VoiceOver's "Move to Another Wall": the camera whose new wall is being asked for.
    @State private var rehoming: SavedCamera?
    @State private var steering: SavedCamera?
    @State private var signing: SavedCamera?
    @State private var buying = false
    @ObservedObject private var plus = Plus.shared
    @State private var text = ""
    @ObservedObject private var watch = Monitor.shared
    /// A question or a panel of this wall's is open (monitor mode then leaves the wall as it is).
    private var busy: Bool { renaming != nil || moving != nil || rehoming != nil || removing != nil || steering != nil || signing != nil || buying }
    /// How many tiles sit side by side; 0 lets the width of the screen decide.
    @AppStorage("tilesAcross") private var across = 0
    private var columns: [GridItem] {
        across > 0 ? Array(repeating: GridItem(.flexible(), spacing: 8), count: min(across, mostAcross)) : [GridItem(.adaptive(minimum: 165), spacing: 8)]
    }

    private func locked(_ cam: SavedCamera) -> Bool { !plus.open && lib.beyondFree(cam, free: Plus.freeCameras) }
    /// Moves a tile one place along its wall, for VoiceOver and Switch Control, and says where it now is.
    private func place(_ cam: SavedCamera, at index: Int) {
        let wall = lib.visible
        guard wall.indices.contains(index), let from = wall.firstIndex(where: { $0.id == cam.id }), from != index else { return }
        if index < from { lib.reorder(cam.id, before: wall[index].id) } else { lib.reorder(wall[index].id, before: cam.id) }
        // a moment later: VoiceOver reads the tile again as it moves, and would talk over this
        let says = "\(cam.name), now \(index + 1) of \(wall.count) on this wall"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { UIAccessibility.post(notification: .announcement, argument: says) }
    }
    /// A camera signed in to on this device with its own login (not a stream by address, a demonstration or a server's camera).
    private func hasOwnLogin(_ cam: SavedCamera) -> Bool { cam.mainURL == nil && cam.server == nil }

    var body: some View {
        ScrollView {
            if lib.visible.isEmpty {
                Text("No cameras on this wall yet.").foregroundStyle(.secondary).padding(.top, 80)
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(lib.visible) { cam in
                    WallTile(cam: cam, tick: tick)
                        // the touch that brings monitor mode's buttons back opens nothing
                        .onTapGesture { if watch.waking { return }; if locked(cam) { buying = true } else { enlarged = cam } }
                        .contextMenu {
                            Button { text = cam.name; renaming = cam } label: { Label("Rename", systemImage: "pencil") }
                            Menu {
                                ForEach(lib.walls.filter { $0 != lib.group(of: cam) }, id: \.self) { w in Button(w) { lib.move(cam, toWall: w) } }
                                if lib.group(of: cam) != "Home", !lib.walls.contains("Home") { Button("Home") { lib.move(cam, toWall: "Home") } }
                                Divider()
                                Button { text = ""; moving = cam } label: { Label("New Wall…", systemImage: "plus") }
                            } label: { Label("Move to Another Wall", systemImage: "rectangle.grid.2x2") }
                            if hasOwnLogin(cam) { Button { signing = cam } label: { Label("Change Login…", systemImage: "key") } }
                            if cam.mainURL != nil, cam.server == nil, !Library.isDemo(cam) {
                                Button { steering = cam } label: { Label("Turn and Zoom…", systemImage: "arrow.up.and.down.and.arrow.left.and.right") }
                            }
                            Button(role: .destructive) { removing = cam } label: { Label("Remove from Camdwell", systemImage: "trash") }
                        }
                        // a tile is picked up and dropped on another to change the order of the wall
                        .draggable(cam.id.uuidString)
                        .dropDestination(for: String.self) { items, _ in
                            guard let id = items.first.flatMap({ UUID(uuidString: $0) }), id != cam.id else { return false }
                            withAnimation { lib.reorder(id, before: cam.id) }
                            return true
                        }
                        .hoverEffect(.highlight)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(cam.name)
                        // no "Live" or "Not connected" here: the wall does not watch its players, so it could not stay true
                        // (the count of cameras not connected is said under the tiles)
                        .accessibilityValue(locked(cam) ? "Locked" : "")
                        .accessibilityHint(locked(cam) ? "Opens Camdwell Plus, which shows more than \(Plus.freeCameras) cameras" : "Opens this camera large")
                        .accessibilityAddTraits(.isButton)
                        // what the touch-and-hold menu offers, for VoiceOver users, who cannot reach it
                        // (a short list in the order of use: one "Move to Another Wall" asks which wall, however many there are)
                        .accessibilityActions {
                            if cam.mainURL != nil, cam.server == nil, !Library.isDemo(cam) { Button("Turn and Zoom") { steering = cam } }
                            Button("Rename") { text = cam.name; renaming = cam }
                            // the order of the wall, which is otherwise changed by picking a tile up and dropping it
                            if let i = lib.visible.firstIndex(where: { $0.id == cam.id }) {
                                if i > 0 { Button("Earlier on This Wall") { place(cam, at: i - 1) } }
                                if i < lib.visible.count - 1 { Button("Later on This Wall") { place(cam, at: i + 1) } }
                            }
                            Button("Move to Another Wall") { rehoming = cam }
                            if hasOwnLogin(cam) { Button("Change Login") { signing = cam } }
                            Button("Remove from Camdwell") { removing = cam }
                        }
                }
            }
            .padding(8)
            // a wall that is only being watched (monitor mode) says nothing under its tiles unless a camera is not connected
            if !watch.hidden || lib.offline > 0 { Text(summary).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 16) }
            if !lib.visible.isEmpty, !watch.hidden {
                Text("Touch and hold a camera to rename, move or remove it.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
            }
        }
        .refreshable { for p in Players.wall.values { p.wake() }; RootView.syncServers(lib); try? await Task.sleep(nanoseconds: 800_000_000) }
        .scrollIndicators(watch.hidden ? .hidden : .automatic)
        .onChange(of: busy) { _, b in watch.wallBusy = b }
        // this wall is going (its last camera was removed with a question still open): it is busy no more
        .onDisappear { watch.wallBusy = false }
        .overlay(alignment: .bottom) {
            if watch.hint {
                Text("Touch the screen to bring the buttons back.").font(.footnote).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: .capsule).foregroundStyle(.white).padding(.bottom, 24)
                    .allowsHitTesting(false).transition(.opacity)
            }
        }
        .sheet(item: $steering) { cam in PTZSetupForm(cam: cam) { steering = nil }.environmentObject(lib).lockCovered() }
        .sheet(item: $signing) { cam in ChangeLoginForm(cam: cam).environmentObject(lib).lockCovered() }
        .sheet(isPresented: $buying) { PlusScreen().lockCovered() }
        .alert("Rename camera", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $text)
            Button("Rename") { if let c = renaming { lib.rename(c, text) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Name the new wall", isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
            TextField("Wall name", text: $text)
            Button("Move") { if let c = moving, !text.trimmingCharacters(in: .whitespaces).isEmpty { lib.move(c, toWall: text) }; moving = nil }
            Button("Cancel", role: .cancel) { moving = nil }
        } message: { Text("The camera moves to it. A wall is there for as long as it has a camera on it.") }
        .confirmationDialog("Move \(rehoming?.name ?? "this camera") to which wall?", isPresented: Binding(get: { rehoming != nil }, set: { if !$0 { rehoming = nil } }), titleVisibility: .visible) {
            if let c = rehoming {
                ForEach(lib.walls.filter { $0 != lib.group(of: c) }, id: \.self) { w in Button(w) { lib.move(c, toWall: w); rehoming = nil } }
                if lib.group(of: c) != "Home", !lib.walls.contains("Home") { Button("Home") { lib.move(c, toWall: "Home"); rehoming = nil } }
                // the question for the name comes once this one has gone
                Button("New Wall…") { rehoming = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { text = ""; moving = c } }
            }
            Button("Cancel", role: .cancel) { rehoming = nil }
        }
        .confirmationDialog("Remove \(removing?.name ?? "this camera") from Camdwell?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let c = removing { lib.remove(c) }; removing = nil }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { Text("The camera itself is not changed.") }
    }

    var summary: String {
        let n = lib.visible.count
        let base = n == 1 ? "1 camera" : "\(n) cameras"
        return lib.offline == 0 ? base : base + " · \(lib.offline) not connected. Pull down to connect again."
    }
}

/// A tile connects to its camera when it comes on screen and lets go when it scrolls away, so a long wall costs a phone no more than a short one.
struct WallTile: View {
    @EnvironmentObject var lib: Library
    let cam: SavedCamera
    let tick: Int
    @State private var on = false
    @ObservedObject private var plus = Plus.shared

    var body: some View {
        Group {
            if !plus.open, lib.beyondFree(cam, free: Plus.freeCameras) {
                // past the free four: the tile says so, and a tap opens the purchase
                ZStack {
                    Color.black
                    VStack(spacing: 6) {
                        Image(systemName: "lock.fill").font(.title3)
                        Text(cam.name).font(.caption.weight(.semibold)).lineLimit(1)
                        Text("Camdwell Plus").font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                    }.foregroundStyle(.secondary).padding(8)
                }
                .clipShape(.rect(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.15), lineWidth: 1))
            }
            else if on { TileView(cam: cam, player: lib.player(cam), large: false, tick: tick) }
            else {
                ZStack(alignment: .bottomLeading) {
                    Color.black
                    Text(cam.name).font(.caption2.weight(.semibold)).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.black.opacity(0.7), in: .capsule).foregroundStyle(.white).padding(8)
                }
                .clipShape(.rect(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.15), lineWidth: 1))
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .contentShape(.rect)
        .onAppear { on = true }
        .onDisappear { on = false; lib.rest(cam) }
    }
}

/// One picture with its name and, when something is wrong, what is wrong in plain words.
struct TileView: View {
    let cam: SavedCamera
    @ObservedObject var player: LivePlayer
    let large: Bool
    /// A player that already has a picture (the lighter wall stream): shown underneath until this one is live, so enlarging is instant.
    var under: LivePlayer? = nil
    /// Said instead of the player's own words while there is no picture.
    var waiting: String? = nil
    /// Recorded footage held still by the user: the last picture stays, with nothing drawn over it but a mark.
    var paused = false
    var tick = 0
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            StreamView(player: player, tick: tick)
            if paused {
                Image(systemName: "pause.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.85)).padding(18).background(.black.opacity(0.45), in: .circle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("Paused")
            } else if player.ended {
                // the last picture stays in view and nothing is being tried: no spinner, and the words (when they are
                // not said beside the picture) on a dark ground, so that they can be read over it
                let w = waiting ?? player.status
                if !w.isEmpty {
                    Label(w, systemImage: "stop.circle").font(.caption).foregroundStyle(.white).multilineTextAlignment(.center)
                        .padding(.horizontal, 12).padding(.vertical, 7).background(.black.opacity(0.7), in: .capsule).padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if !player.live, !player.keeping {
                if let under, under !== player, under.live {
                    StreamView(player: under, tick: tick)
                } else {
                    VStack(spacing: 8) {
                        // a spinner means Camdwell is still trying; a warning means it is waiting for the user
                        if player.halted { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).font(large ? .title2 : .body) }
                        else { ProgressView().controlSize(.small) }
                        Text(waiting ?? player.status).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .lineLimit(large ? 6 : 3).minimumScaleFactor(0.8).padding(.horizontal, 12)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if !large {
                // the dot tells at a glance which pictures are live: green, waiting for the user (orange), or still trying
                HStack(spacing: 5) {
                    Circle().fill(player.live ? Color.green : player.halted ? .orange : .gray).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(cam.name).font((width == .regular ? Font.caption : .caption2).weight(.semibold)).lineLimit(1).truncationMode(.middle)
                }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.black.opacity(0.7), in: .capsule).foregroundStyle(.white).padding(8)
            }
        }
        .clipShape(.rect(cornerRadius: large ? 0 : 10))
        .overlay(RoundedRectangle(cornerRadius: large ? 0 : 10).stroke(.white.opacity(large ? 0 : 0.15), lineWidth: 1))
    }
}
