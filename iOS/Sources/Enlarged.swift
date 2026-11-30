import SwiftUI
import CamKit

/// One camera filling the screen in full quality, with its controls. The wall keeps running behind it.
struct EnlargedScreen: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.horizontalSizeClass) private var horizontal
    let cam: SavedCamera
    @StateObject private var player = LivePlayer()
    @AppStorage("sound") private var sound = false
    /// Set when the camera could not deliver its full-quality picture and the lighter one is shown instead.
    @State private var lighter = false
    /// Looking back through the recorder: true while recorded footage (not the live picture) is on screen.
    @State private var recorded = false
    @State private var lookWhen = Date().addingTimeInterval(-300)
    /// When the footage now playing began to show: with `lookWhen` this tells where in the recording the picture is.
    @State private var askedAt = Date()
    /// Where recorded footage was stopped by the Pause button; nil while it runs.
    @State private var pausedAt: Date?
    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    /// Where a zoomed picture has been dragged to, the drag in progress, and the picture's size on screen.
    @State private var moved = CGSize.zero
    @State private var drag = CGSize.zero
    @State private var shown = CGSize.zero
    /// With the picture filling the screen the controls stay out of its way until asked for.
    @State private var panel = false
    /// The picture fills the screen because its button was pressed (a phone held upright, or a tablet).
    @State private var full = false
    /// In full screen a tap hides the buttons over the picture, and another brings them back.
    @State private var bare = false
    @State private var signing = false
    @State private var recorderLogin: String?

    /// The picture fills the screen: a phone on its side, or the full-screen button.
    private var filling: Bool { vertical == .compact || full }
    /// Full screen on a phone held upright: the picture is turned on its side so it fills the screen, which is what
    /// turning the phone would do if its rotation were not locked.
    private var turned: Bool { full && vertical != .compact && horizontal == .compact }
    private var current: SavedCamera { lib.cameras.first { $0.id == cam.id } ?? cam }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if filling {
                // the picture fills the screen; the controls slide in over it when asked for
                if turned {
                    GeometryReader { g in
                        video.frame(width: g.size.height, height: g.size.width).rotationEffect(.degrees(90)).position(x: g.size.width / 2, y: g.size.height / 2)
                    }
                    .ignoresSafeArea()
                } else { video.ignoresSafeArea() }
                if !bare {
                    VStack {
                        HStack(alignment: .top) {
                            round("chevron.down", "Back to all cameras") { dismiss() }
                            Spacer()
                            if full { round("arrow.down.right.and.arrow.up.left", "Leave full screen") { withAnimation { full = false; panel = false } } }
                            if !panel { round("slider.horizontal.3", "Show the controls") { withAnimation { panel = true } } }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 6).padding(.top, 8)
                }
                if panel {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        ScrollView {
                            VStack(spacing: 12) {
                                HStack {
                                    Spacer()
                                    Button { withAnimation { panel = false } } label: { Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).background(.white.opacity(0.12), in: .circle) }
                                        .accessibilityLabel("Hide the controls")
                                }
                                header; controls
                            }.padding(10)
                        }
                        .frame(width: 290)
                        .background(.black.opacity(0.72))
                    }
                    .transition(.move(edge: .trailing))
                }
            } else {
                VStack(spacing: 10) {
                    header.padding(.horizontal, 12).padding(.top, 6)
                    video
                    ScrollView { controls.padding(.horizontal, 12) }
                }
            }
        }
        .foregroundStyle(.white)
        .statusBarHidden(filling)
        .onAppear {
            player.soundOn = sound
            Players.enlarged = { [weak player] in player }
            playLive()
            // A camera on a slow link may never get a complete full-quality picture through: after a fair wait, stay on its lighter one.
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak player] in
                guard let player, !recorded, player.drawn == 0, !player.halted, let (url, c) = lib.stream(cam, main: false), url != lib.stream(cam, main: true)?.0 else { return }
                lighter = true
                player.play(url, c)
            }
        }
        .onChange(of: sound) { _, on in player.soundOn = on }
        // Once this view's own picture is here the tile's is let go: many cameras serve only two or three viewers at a
        // time, and a phone on mobile data should not pay for a picture nobody can see. The tile connects again on return.
        .onChange(of: player.live) { _, live in
            if live { lib.rest(cam) }
            if live, recorded { askedAt = Date() }            // the recording's clock runs from its first picture
        }
        .onDisappear { player.stop(); Players.enlarged = nil }
        .sheet(isPresented: $signing) { ChangeLoginForm(cam: current).environmentObject(lib) }
        .sheet(item: Binding(get: { recorderLogin.map { Named(id: $0) } }, set: { recorderLogin = $0?.id })) { h in
            NavigationStack {
                RecorderLoginScreen(host: h.id)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { recorderLogin = nil } } }
            }
            .environmentObject(lib)
        }
        #if DEVTOOLS
        .onReceive(NotificationCenter.default.publisher(for: DevTest.lookBackNote)) { n in
            guard let v = n.object as? Double else { return }
            if v > 0 { lookWhen = Date().addingTimeInterval(-v); playRecorded() } else if v == 0 { playLive() } else { skip(v + 100_000) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 13) { DevTest.say("enlarged \(cam.name) recorded=\(recorded) live=\(player.live) drawn=\(player.drawn) status=\(player.status)") }
        }
        .onAppear { if DevTest.args.contains("--dev-full") { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { full = true } } }
        #endif
    }

    private struct Named: Identifiable { let id: String }

    /// A round button that sits over the picture.
    private func round(_ icon: String, _ says: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).font(.title3.weight(.semibold)).frame(width: 44, height: 44).background(.black.opacity(0.45), in: .circle) }
            .accessibilityLabel(says)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if !filling {
                Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 44, height: 44).background(.white.opacity(0.12), in: .circle) }
                    .accessibilityLabel("Back to all cameras").keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(cam.name).font(.headline).lineLimit(2).minimumScaleFactor(0.75)
                let a = EnlargedScreen.about(cam)
                if !a.isEmpty { Text(a).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if player.hasSound {
                Button { sound.toggle() } label: {
                    Image(systemName: sound ? "speaker.wave.2.fill" : "speaker.slash.fill").font(.title3).frame(width: 44, height: 44)
                        .background(sound ? AnyShapeStyle(.tint) : AnyShapeStyle(.white.opacity(0.12)), in: .circle)
                }
                .accessibilityLabel(sound ? "Sound is on. Turn it off" : "Sound is off. Turn it on")
            }
            if !filling {
                Button { withAnimation { full = true; bare = false } } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.title3).frame(width: 44, height: 44).background(.white.opacity(0.12), in: .circle) }
                    .accessibilityLabel("Fill the screen with the picture")
            }
        }
    }

    /// Keeps a dragged picture from leaving its frame: it can move only as far as the zoom has pushed its edges out.
    private func held(_ o: CGSize) -> CGSize {
        let z = max(zoom * pinch, 1), mx = shown.width * (z - 1) / 2, my = shown.height * (z - 1) / 2
        return CGSize(width: min(max(o.width, -mx), mx), height: min(max(o.height, -my), my))
    }

    /// What is said over a recording that has no picture: the recorder's own trouble once it has spoken, the general
    /// explanation while it is still being asked.
    private var waitingWords: String? {
        guard recorded else { return nil }
        if player.halted || !player.status.hasPrefix("Connecting") { return player.status }
        return "Asking the recorder for this time… If nothing appears, it has no footage from then, or cannot be reached."
    }

    private var video: some View {
        TileView(cam: cam, player: player, large: true, under: recorded ? nil : Players.wall[cam.id], waiting: waitingWords, paused: pausedAt != nil)
            .aspectRatio(16 / 9, contentMode: .fit)
            .background(GeometryReader { g in Color.clear.onAppear { shown = g.size }.onChange(of: g.size) { _, n in shown = n; moved = held(moved) } })
            .scaleEffect(zoom * pinch)
            .offset(held(CGSize(width: moved.width + drag.width, height: moved.height + drag.height)))
            .gesture(MagnifyGesture().onChanged { pinch = $0.magnification }.onEnded { _ in zoom = min(max(zoom * pinch, 1), 6); pinch = 1; withAnimation { moved = held(moved) } })
            // a zoomed picture is dragged about to see its other parts; at full size a pull downwards closes the view
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { drag = $0.translation }
                .onEnded { v in moved = held(CGSize(width: moved.width + v.translation.width, height: moved.height + v.translation.height)); drag = .zero },
                including: zoom * pinch > 1.01 ? .all : .subviews)
            .simultaneousGesture(DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { v in
                if zoom * pinch <= 1.01, v.translation.height > 110, abs(v.translation.width) < 90 { dismiss() }
            })
            .onTapGesture(count: 2) { withAnimation { if zoom > 1 { zoom = 1; moved = .zero } else { zoom = 2.5 } } }
            .onTapGesture { if filling, !panel { withAnimation { bare.toggle() } } }
            .clipped()
            .frame(maxWidth: .infinity)
            .accessibilityLabel(recorded ? "Recorded picture from \(cam.name)" : "Live picture from \(cam.name)")
            .accessibilityHint("Pinch or double tap to zoom. Pull down to go back")
            .accessibilityAction(.escape) { dismiss() }
    }

    @ViewBuilder private var controls: some View {
        VStack(spacing: 14) {
            if !player.live, pausedAt == nil, !recorded {
                // no picture: what can be done about it is offered here, not left to be guessed
                HStack(spacing: 10) {
                    if !player.halted, !player.status.hasPrefix("Connecting") { Button { player.wake() } label: { Label("Try Again", systemImage: "arrow.clockwise") }.buttonStyle(.bordered) }
                    if player.halted, cam.mainURL == nil, cam.server == nil {
                        Button { signing = true } label: { Label("Change Login…", systemImage: "key") }.buttonStyle(.borderedProminent)
                    }
                }
                .font(.footnote)
            }
            if lighter, player.live {
                Label("Showing the lighter picture: the full-quality one is not arriving fast enough.", systemImage: "wifi.exclamationmark").font(.footnote).foregroundStyle(.yellow)
            }
            if !player.trouble.isEmpty, player.live {
                Label(player.trouble, systemImage: "tortoise").font(.footnote).foregroundStyle(.yellow)
            }
            if !player.soundNote.isEmpty {
                Label(player.soundNote, systemImage: "speaker.slash").font(.footnote).foregroundStyle(.yellow)
            }
            CaptureRow(cam: cam, player: player)
            if lib.canLookBack(current) { lookBack }
            else if let host = current.nvrHost {
                Button { recorderLogin = host } label: {
                    Label("To look back through this camera's recorder, save the recorder's login.", systemImage: "clock.arrow.circlepath").font(.footnote).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
            }
            if cam.ptzProfile != nil, cam.ptzService != nil {
                if recorded { Text("Go back to Live to turn and zoom this camera.").font(.footnote).foregroundStyle(.secondary) }
                else { PhonePTZPad(cam: cam) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var lookBack: some View {
        // buttons flow onto as many rows as the text size needs, and are never squeezed until their words break
        let flow = [GridItem(.adaptive(minimum: 92), spacing: 8)]
        return VStack(spacing: 10) {
            if recorded {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { liveButton; pauseButton; playingFrom; Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: 6) { HStack(spacing: 10) { liveButton; pauseButton }; playingFrom }.frame(maxWidth: .infinity, alignment: .leading)
                }
                LazyVGrid(columns: flow, spacing: 8) {
                    ForEach([("−10 min", -600.0), ("−1 min", -60.0), ("+1 min", 60.0), ("+10 min", 600.0)], id: \.0) { label, dt in
                        Button { skip(dt) } label: { Text(label).lineLimit(1).fixedSize().frame(maxWidth: .infinity) }.buttonStyle(.bordered).font(.footnote)
                            .accessibilityLabel(dt < 0 ? "Back \(Int(-dt / 60)) minutes" : "Forward \(Int(dt / 60)) minutes")
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary).accessibilityHidden(true); picker; playButton }
                    VStack(spacing: 8) { picker; playButton }
                }
                LazyVGrid(columns: flow, spacing: 8) {
                    ForEach([("1 min ago", -60.0), ("15 min ago", -900.0), ("1 hour ago", -3600.0), ("1 day ago", -86400.0)], id: \.0) { label, dt in
                        Button { lookWhen = Date().addingTimeInterval(dt); playRecorded() } label: { Text(label).lineLimit(1).fixedSize().frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered).font(.footnote).accessibilityLabel("Look back to " + label)
                    }
                }
            }
        }
        .padding(12).background(.white.opacity(0.07), in: .rect(cornerRadius: 14))
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
    private var liveButton: some View { Button { playLive() } label: { Label("Live", systemImage: "dot.radiowaves.left.and.right") }.buttonStyle(.borderedProminent) }
    private var pauseButton: some View {
        Button { if pausedAt == nil { pause() } else { resume() } } label: { Image(systemName: pausedAt == nil ? "pause.fill" : "play.fill").frame(minWidth: 22) }
            .buttonStyle(.bordered).accessibilityLabel(pausedAt == nil ? "Pause the recording" : "Play the recording on")
    }
    /// The moment the recording on screen was made: a clock that runs with the footage.
    private var playingFrom: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            Text(position(at: t.date).formatted(date: .abbreviated, time: .standard)).font(.footnote).monospacedDigit().foregroundStyle(.secondary).lineLimit(2)
                .accessibilityLabel("Recorded " + position(at: t.date).formatted(date: .abbreviated, time: .shortened))
        }
    }
    private var picker: some View { DatePicker("Time to look back to", selection: $lookWhen, in: ...Date()).labelsHidden() }
    private var playButton: some View { Button("Play") { playRecorded() }.buttonStyle(.borderedProminent) }

    /// Where in the recording the picture is at a given moment.
    private func position(at now: Date) -> Date {
        if let p = pausedAt { return p }
        return player.live ? lookWhen.addingTimeInterval(now.timeIntervalSince(askedAt)) : lookWhen
    }

    /// The small print under the name: what the camera is and where it is reached.
    static func about(_ cam: SavedCamera) -> String {
        let what = [cam.maker, cam.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let place = cam.server != nil ? "through " + cam.ip : cam.mainURL == nil ? cam.ip : (cam.nvrHost.map { "recorder " + $0 } ?? "")
        return [what, place].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func playRecorded() {
        guard let (url, c) = lib.lookBack(current, from: lookWhen) else { return }
        recorded = true; lighter = false; askedAt = Date(); pausedAt = nil
        player.play(url, c)
    }

    private func playLive() {
        recorded = false; pausedAt = nil
        if let (url, c) = lib.stream(current, main: true) { player.play(url, c) }
        else { player.halt("This camera's login is not saved on this device. Change its login to type it again.") }
    }

    private func pause() {
        pausedAt = position(at: Date())
        player.stop()
    }

    private func resume() {
        guard let p = pausedAt else { return }
        lookWhen = p
        playRecorded()
    }

    /// Jumps within the recording, from where the picture is now. Going past the present returns to the live picture.
    private func skip(_ seconds: Double) {
        let now = Date()
        let at = position(at: now).addingTimeInterval(seconds)
        if at > now.addingTimeInterval(-15) { playLive(); return }
        lookWhen = at
        playRecorded()
    }
}

/// On-screen controls for a camera that can turn and zoom. Hold a button to move; let go to stop.
struct PhonePTZPad: View {
    @EnvironmentObject var lib: Library
    let cam: SavedCamera
    @StateObject private var ptz = PTZController()

    private func hold(_ pan: Double, _ tilt: Double, _ zoom: Double, _ icon: String, _ what: String) -> some View {
        Image(systemName: icon).font(.system(size: 20, weight: .bold)).frame(width: 54, height: 54)
            .background(.white.opacity(0.14), in: .rect(cornerRadius: 12)).contentShape(.rect)
            // "pressing" turns false however the touch ends, also when the screen takes it away for a scroll or an edge
            // swipe: the camera is always told to stop
            .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 80, perform: {}) { down in
                if down { Haptic.tap(); ptz.move(pan: pan, tilt: tilt, zoom: zoom) } else { ptz.stop() }
            }
            .accessibilityLabel(what).accessibilityHint("Hold to move, let go to stop").accessibilityAddTraits(.isButton)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 18) {
                VStack(spacing: 5) {
                    hold(0, 0.5, 0, "chevron.up", "Tilt up")
                    HStack(spacing: 5) {
                        hold(-0.5, 0, 0, "chevron.left", "Turn left")
                        Image(systemName: "dot.scope").frame(width: 54, height: 54).foregroundStyle(.secondary).accessibilityHidden(true)
                        hold(0.5, 0, 0, "chevron.right", "Turn right")
                    }
                    hold(0, -0.5, 0, "chevron.down", "Tilt down")
                }
                VStack(spacing: 5) {
                    hold(0, 0, 0.5, "plus.magnifyingglass", "Zoom in")
                    hold(0, 0, -0.5, "minus.magnifyingglass", "Zoom out")
                }
            }
            if !ptz.presets.isEmpty {
                Menu {
                    ForEach(ptz.presets) { p in Button(p.name) { Haptic.tap(); ptz.go(p) } }
                } label: { Label("Saved Views", systemImage: "scope").padding(.horizontal, 14).padding(.vertical, 9).background(.white.opacity(0.14), in: .capsule) }
            }
            if !ptz.note.isEmpty { Text(ptz.note).font(.caption).foregroundStyle(.orange) }
        }
        .padding(12).background(.white.opacity(0.07), in: .rect(cornerRadius: 14))
        .onAppear { ptz.attach(cam, lib.ptzLogin(cam), twin: lib.serverTwin(of: cam)) }
        .onDisappear { ptz.stop() }
    }
}
