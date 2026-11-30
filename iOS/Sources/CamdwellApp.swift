import SwiftUI
import CamKit

@main
struct CamdwellApp: App {
    @StateObject private var lib = Library()
    @StateObject private var setup = SetupModel()
    @Environment(\.scenePhase) private var phase
    @AppStorage("keepAwake") private var keepAwake = true

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(lib).environmentObject(setup)
                .preferredColorScheme(.dark)
                .tint(Color(red: 0.42, green: 0.62, blue: 1.0))
        }
        .onChange(of: phase) { _, now in
            // iOS cuts an app's connections while it is in the background: ask every picture on screen again on return
            if now == .active { for p in Players.wall.values { p.wake() }; Players.enlarged?()?.wake() }
            // a camera wall is watched, not touched: the screen stays on while Camdwell is in front, unless switched off in Settings
            UIApplication.shared.isIdleTimerDisabled = keepAwake && now == .active
        }
        .onChange(of: keepAwake) { _, on in UIApplication.shared.isIdleTimerDisabled = on && phase == .active }
    }
}

enum Panel: String, Identifiable { case find, stream, settings; var id: String { rawValue } }

struct RootView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var setup: SetupModel
    @State private var panel: Panel?
    @State private var enlarged: SavedCamera?
    /// Goes up when the enlarged view closes, so tiles take their video layers back.
    @State private var tick = 0

    @AppStorage("tilesAcross") private var across = 0
    var body: some View {
        NavigationStack {
            Group {
                if lib.cameras.isEmpty { WelcomeView(panel: $panel) }
                else { WallScreen(enlarged: $enlarged, tick: tick) }
            }
            .background(Color.black)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if lib.walls.count > 1 {
                        Menu {
                            ForEach(lib.walls, id: \.self) { w in
                                Button { lib.show(wall: w) } label: { if w == lib.wall { Label(w, systemImage: "checkmark") } else { Text(w) } }
                            }
                        } label: {
                            HStack(spacing: 5) { Text(lib.wall).font(.headline); Image(systemName: "chevron.down").font(.caption.weight(.bold)) }
                                .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6).background(.white.opacity(0.12), in: .capsule)
                        }
                        .accessibilityLabel("Wall: \(lib.wall). Choose another wall")
                    } else { Text("Camdwell").font(.headline) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Tiles across", selection: $across) {
                            Text("Automatic").tag(0)
                            ForEach([1, 2, 3, 4, 5, 6], id: \.self) { n in Text(n == 1 ? "1 across" : "\(n) across").tag(n) }
                        }
                    } label: { Image(systemName: "square.grid.2x2") }
                    .accessibilityLabel("How many tiles across")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { panel = .find } label: { Label("Find Cameras on This Network", systemImage: "dot.radiowaves.left.and.right") }
                        Button { panel = .stream } label: { Label("Add a Stream by Address", systemImage: "link") }
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add cameras")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { panel = .settings } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                }
            }
        }
        .sheet(item: $panel) { p in
            switch p {
            case .find: FindScreen(model: setup)
            case .stream: AddStreamScreen()
            case .settings: SettingsScreen()
            }
        }
        .fullScreenCover(item: $enlarged, onDismiss: { tick += 1 }) { cam in
            EnlargedScreen(cam: lib.cameras.first { $0.id == cam.id } ?? cam)
        }
        .onAppear {
            Plus.shared.start()
            // the walls are brought into step with each server once at start: new cameras, removed ones, changed names
            for base in lib.servers {
                DispatchQueue.global(qos: .utility).async {
                    let (r, list) = ServerLink.shared.cameras(base)
                    if r == .ok { DispatchQueue.main.async { lib.syncServer(base, list) } }
                }
            }
            #if DEVTOOLS
            DevTest.start(lib: lib, setup: setup, panel: { panel = $0 }, enlarge: { enlarged = $0 })
            #endif
        }
    }
}

struct WelcomeView: View {
    @EnvironmentObject var lib: Library
    @Binding var panel: Panel?
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "video.fill").font(.system(size: 52)).foregroundStyle(.tint)
            Text("Welcome to Camdwell").font(.title.weight(.semibold))
            Text("Camdwell finds the cameras on your network and shows them all on one screen. It talks to your cameras and nothing else.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            Button { panel = .find } label: { Text("Find my cameras").frame(maxWidth: 260) }.buttonStyle(.borderedProminent).controlSize(.large)
            Button("Add a stream by its address") { panel = .stream }
            Button("Try it with demonstration cameras") { lib.addDemo() }
            Text("Your device will ask to let Camdwell find devices on your local network. Choose Allow, or it cannot see your cameras.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Spacer()
            Text("Have Camdwell on a Mac already? Its camera list can be brought in under Settings.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: the wall

struct WallScreen: View {
    @EnvironmentObject var lib: Library
    @Binding var enlarged: SavedCamera?
    let tick: Int
    @State private var renaming: SavedCamera?
    @State private var moving: SavedCamera?
    @State private var removing: SavedCamera?
    @State private var steering: SavedCamera?
    @State private var buying = false
    @ObservedObject private var plus = Plus.shared
    @State private var text = ""
    /// How many tiles sit side by side; 0 lets the width of the screen decide.
    @AppStorage("tilesAcross") private var across = 0
    private var columns: [GridItem] {
        across > 0 ? Array(repeating: GridItem(.flexible(), spacing: 8), count: across) : [GridItem(.adaptive(minimum: 165), spacing: 8)]
    }

    var body: some View {
        ScrollView {
            if lib.visible.isEmpty {
                Text("No cameras on this wall yet.").foregroundStyle(.secondary).padding(.top, 80)
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(lib.visible) { cam in
                    WallTile(cam: cam, tick: tick)
                        .onTapGesture { if !plus.open, lib.beyondFree(cam, free: Plus.freeCameras) { buying = true } else { enlarged = cam } }
                        .contextMenu {
                            Button { text = cam.name; renaming = cam } label: { Label("Rename", systemImage: "pencil") }
                            Button { text = lib.group(of: cam); moving = cam } label: { Label("Move to Another Wall", systemImage: "rectangle.grid.2x2") }
                            if cam.mainURL != nil, cam.server == nil { Button { steering = cam } label: { Label("Turn and Zoom…", systemImage: "arrow.up.and.down.and.arrow.left.and.right") } }
                            Button(role: .destructive) { removing = cam } label: { Label("Remove from Camdwell", systemImage: "trash") }
                        }
                        .accessibilityLabel(cam.name).accessibilityHint("Opens this camera large").accessibilityAddTraits(.isButton)
                }
            }
            .padding(8)
            Text(summary).font(.footnote).foregroundStyle(.secondary).padding(.bottom, 14)
        }
        .refreshable { for p in Players.wall.values { p.wake() }; try? await Task.sleep(nanoseconds: 800_000_000) }
        .sheet(item: $steering) { cam in PTZSetupForm(cam: cam) { steering = nil }.environmentObject(lib) }
        .sheet(isPresented: $buying) { PlusScreen() }
        .alert("Rename camera", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $text)
            Button("Rename") { if let c = renaming { lib.rename(c, text) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Which wall should this camera be on?", isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
            TextField("Wall name", text: $text)
            Button("Move") { if let c = moving { lib.move(c, toWall: text) }; moving = nil }
            Button("Cancel", role: .cancel) { moving = nil }
        } message: { Text("Type a new name to make a new wall. Home is the main wall.") }
        .confirmationDialog("Remove \(removing?.name ?? "this camera") from Camdwell?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let c = removing { lib.remove(c) }; removing = nil }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { Text("The camera itself is not changed.") }
    }

    var summary: String {
        let n = lib.visible.count
        let base = n == 1 ? "1 camera" : "\(n) cameras"
        return lib.offline == 0 ? base : base + " · \(lib.offline) not connected"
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
                        Text("Camdwell Plus shows more than \(Plus.freeCameras) cameras").font(.caption2).multilineTextAlignment(.center)
                    }.foregroundStyle(.secondary).padding(8)
                }
                .clipShape(.rect(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.15), lineWidth: 1))
            }
            else if on { TileView(cam: cam, player: lib.player(cam), large: false, tick: tick) }
            else {
                ZStack(alignment: .bottomLeading) {
                    Color.black
                    Text(cam.name).font(.system(size: 11, weight: .semibold)).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: .capsule).foregroundStyle(.white).padding(8)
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
    var tick = 0

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            StreamView(player: player, tick: tick)
            if !player.live {
                if let under, under !== player, under.live {
                    StreamView(player: under, tick: tick)
                } else {
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(waiting ?? player.status).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 12)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if !large || !player.trouble.isEmpty {
                HStack(spacing: 6) {
                    if !large { Text(cam.name).font(.system(size: 11, weight: .semibold)).lineLimit(1) }
                    if !player.trouble.isEmpty {
                        Label(large ? player.trouble : "slow", systemImage: "exclamationmark.triangle.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(.yellow).lineLimit(1)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.55), in: .capsule).foregroundStyle(.white).padding(8)
            }
        }
        .clipShape(.rect(cornerRadius: large ? 0 : 10))
        .overlay(RoundedRectangle(cornerRadius: large ? 0 : 10).stroke(.white.opacity(large ? 0 : 0.15), lineWidth: 1))
    }
}
