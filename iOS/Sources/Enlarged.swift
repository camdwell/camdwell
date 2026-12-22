import SwiftUI
import UIKit
import CamKit

/// The enlarged view of one camera after another: a swipe sideways moves to the camera before or after it on the wall,
/// and past the last one comes the first again.
struct EnlargedPager: View {
    @EnvironmentObject var lib: Library
    @ObservedObject private var plus = Plus.shared
    @State private var cam: SavedCamera
    /// When opened from an event, begin at the event's start instead of going live first.
    @State private var startAt: Date?
    /// Full screen is kept from one camera to the next.
    @State private var full = false
    @State private var forward = true

    init(cam: SavedCamera, startAt: Date? = nil) {
        _cam = State(initialValue: cam)
        _startAt = State(initialValue: startAt)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            EnlargedScreen(cam: lib.cameras.first { $0.id == cam.id } ?? cam, startAt: startAt, full: $full, step: step)
                .id(cam.id)
                .transition(.asymmetric(insertion: .move(edge: forward ? .trailing : .leading), removal: .move(edge: forward ? .leading : .trailing)))
        }
        // this view covers the whole app, the lock screen too: so it carries the lock itself
        .lockCovered()
    }

    /// The cameras of this wall that may be opened, in the order of their tiles.
    private var list: [SavedCamera] { lib.visible.filter { plus.open || !lib.beyondFree($0, free: Plus.freeCameras) } }

    private func step(_ by: Int) {
        let l = list
        guard l.count > 1, let i = l.firstIndex(where: { $0.id == cam.id }) else { return }
        let next = l[((i + by) % l.count + l.count) % l.count]
        forward = by > 0                                   // the direction is set first, so the leaving picture slides the right way
        startAt = nil
        DispatchQueue.main.async { withAnimation(.easeInOut(duration: 0.25)) { cam = next } }
    }
}

/// One camera filling the screen in full quality, with its controls. The wall keeps running behind it.
struct EnlargedScreen: View {
    private static let scrubPreviewQueue = DispatchQueue(label: "camdwell.scrub-preview", qos: .utility)
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.dynamicTypeSize) private var typeSize
    let cam: SavedCamera
    let startAt: Date?
    /// The picture fills the screen because its button was pressed (a phone held upright, or a tablet).
    @Binding var full: Bool
    /// Moves to the next camera on the wall (1) or the one before (-1).
    var step: (Int) -> Void = { _ in }
    @StateObject private var player = LivePlayer()
    /// VoiceOver is put on the timeline when the Live button is used: the button goes away with the recording.
    @AccessibilityFocusState private var timelineFocused: Bool
    /// This camera in a floating window over other apps.
    @StateObject private var pip = PiP()
    @AppStorage("pipAuto") private var pipAuto = false
    @AppStorage("lockOnOpen") private var lockOnOpen = false
    @AppStorage("sound") private var sound = false
    /// This camera's own Enhance switch (kept by `EnhanceSwitch`).
    @State private var enhanceOn = false
    @State private var enhancing = false
    /// The wall tile of this camera has given up its place at the camera to this view (a camera with room for few viewers).
    @State private var yielded = false
    @AppStorage("enhanceShown") private var enhanceShown = false
    /// Set when the camera could not deliver its full-quality picture and the lighter one is shown instead.
    @State private var lighter = false
    /// Looking back through the recorder: true while recorded footage (not the live picture) is on screen.
    @State private var recorded = false
    // Scoped to this camera and recording session. Never rewrite the user's wall.
    @State private var fallback: SavedCamera?
    private var playbackCamera: SavedCamera { fallback ?? current }
    @State private var lookWhen = Date().addingTimeInterval(-300)
    /// When the footage now playing began to show: with `lookWhen` this tells where in the recording the picture is.
    @State private var askedAt = Date()
    /// Where recorded footage was stopped by the Pause button; nil while it runs.
    @State private var pausedAt: Date?
    /// How fast the recording plays. Only a recording that a Camdwell server plays itself can go faster or slower.
    @State private var speed = 1.0
    /// Set for the next request only: the exact moment the picture is to carry on from (after a hold, or a change of
    /// speed), so that it does not jump back to the complete picture before it.
    @State private var carryOnFrom: Date?
    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    /// Where a zoomed picture has been dragged to, the drag in progress, and the picture's size on screen.
    @State private var moved = CGSize.zero
    @State private var drag = CGSize.zero
    @State private var shown = CGSize.zero
    /// With the picture filling the screen the controls stay out of its way until asked for.
    @State private var panel = false
    /// In full screen a tap hides the buttons over the picture, and another brings them back.
    @State private var bare = false
    @State private var signing = false
    @State private var steering = false
    @State private var recorderLogin: String?
    /// The stream chosen with the HD and SD buttons, kept from one camera to the next ("" until it is first chosen).
    @AppStorage("bigQuality") private var pref = ""
    /// Set when lighter footage was asked of a recorder that sent none, and its full-quality footage is shown instead.
    @State private var fuller = false
    /// Goes up with every stream asked for, so that a wait for an earlier one does not act on this one.
    @State private var asked = 0
    /// The start and end marked on the timeline for saving the stretch between them, and what became of the last save.
    @State private var marks = ClipMarks()
    @State private var clipNote = ""
    /// A marked stretch is being fetched from the server that recorded it.
    @State private var clipFetching = false
    /// A finished clip is being handed to Photos (its file must stay where it is until that is done).
    @State private var clipSaving = false
    /// A marked stretch is being kept as it plays: where it ends, and which stream it is (see `asked`).
    @State private var clipPlaying: PlayedClip?
    /// The last clip saved, for sharing.
    @State private var clipFile: URL?

    private var wantHD: Bool { StreamChoice.wantsHD(pref, current) }
    /// Whether what is on screen now has another stream to change to.
    private var canSwap: Bool { recorded ? lib.twoRecorded(playbackCamera) : lib.twoStreams(current) }
    /// Which button shows as chosen: until one has been, recorded footage comes as its source gives it.
    private var chosenHD: Bool { recorded && pref.isEmpty ? current.server == nil && current.recServer == nil : wantHD }
    /// Which stream is on screen, where that is known: a server says so itself.
    private var quality: String {
        if !player.served.isEmpty { return player.served }
        if recorded { return fuller ? "hd" : lib.twoRecorded(playbackCamera) ? (chosenHD ? "hd" : "sd") : "" }
        return lighter ? "sd" : lib.twoStreams(current) ? (wantHD ? "hd" : "sd") : ""
    }
    /// "HD · 1920×1080 · 3.2 Mbit/s", once there is a picture.
    private var streamWords: String { player.live ? StreamChoice.words(quality: quality, picture: player.picture, kbps: player.kbps) : "" }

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
                // In full screen a tap hides the buttons over the picture; the way back never goes, it only fades.
                VStack {
                    HStack(alignment: .top) {
                        round("chevron.down", "Back to all cameras", faint: bare) { dismiss() }
                        Spacer()
                        if !bare, full { round("arrow.down.right.and.arrow.up.left", "Leave full screen") { withAnimation { full = false; panel = false } } }
                        if !bare, !panel { round("slider.horizontal.3", "Show the controls") { withAnimation { panel = true } } }
                    }
                    Spacer()
                    // bottom left, where the camera's own timestamp is not (that sits at the top), and on one line
                    if !bare, !streamWords.isEmpty {
                        HStack {
                            Text(streamWords).font(.caption.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.black.opacity(0.6), in: .capsule)
                                .accessibilityLabel("Stream: \(streamWords)")
                            Spacer(minLength: 0)
                        }
                        .padding(.bottom, player.clipSeconds != nil ? 44 : 4)       // clear of the red "REC" mark
                    }
                }
                .padding(.horizontal, 6).padding(.top, 8)
                if panel {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        controlsScroll {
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
                GeometryReader { g in
                    if horizontal == .regular, g.size.width > g.size.height {
                        // a tablet held wide: the controls stand in a column beside the picture, not under it
                        VStack(spacing: 10) {
                            header.padding(.horizontal, 12).padding(.top, 6).zIndex(1)
                            HStack(alignment: .top, spacing: 12) {
                                video
                                controlsScroll { controls.padding(.trailing, 12) }.frame(width: 380)
                            }
                            .padding(.leading, 12)
                        }
                        .frame(width: g.size.width, height: g.size.height)
                    } else {
                        VStack(spacing: 10) {
                            header.padding(.horizontal, 12).padding(.top, 6).zIndex(1)
                            video
                            // on a tablet the controls keep a width a hand can reach across
                            controlsScroll { controls.padding(.horizontal, 12).frame(maxWidth: 560).frame(maxWidth: .infinity) }
                        }
                        .frame(width: g.size.width, height: g.size.height)
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .statusBarHidden(filling)
        .modifier(EnhanceSwitch(camera: cam.id.uuidString, on: $enhanceOn))
        .onAppear {
            player.soundOn = sound; player.enhanceFor = cam.id.uuidString
            let activePlayer = player
            Players.enlarged = { [weak activePlayer] in activePlayer }
            Players.enlargedCamera = cam.id
            if let startAt { lookWhen = startAt; playRecorded() } else { playLive() }
            // with Lock Camdwell on a camera never floats by itself: only the button puts one in view while locked
            pip.attach(player.layer, auto: FloatState.byItself(setting: pipAuto, locks: lockOnOpen))
            pip.onPlaying = { playing in
                // the window's pause and play: a recording is held and carried on as by its own button; a live picture
                // lets go of its camera and takes it up again
                if recorded { if playing { resume() } else { pause() } }
                else if playing { player.wake() } else { player.rest() }
            }
        }
        .onChange(of: pipAuto) { _, on in pip.attach(player.layer, auto: FloatState.byItself(setting: on, locks: lockOnOpen)) }
        .onChange(of: lockOnOpen) { _, locks in pip.attach(player.layer, auto: FloatState.byItself(setting: pipAuto, locks: locks)) }
        .onChange(of: sound) { _, on in player.soundOn = on }
        // a picture stepped to says exactly when it was recorded: the timeline and the clock follow it
        .onChange(of: player.stepTime) { _, t in if let t, recorded, pausedAt != nil { pausedAt = Date(timeIntervalSince1970: t) } }
        // a step that could not be made is said aloud too: the note below the buttons is easily missed by ear
        .onChange(of: player.stepNote) { _, note in if !note.isEmpty { UIAccessibility.post(notification: .announcement, argument: note) } }
        // a recording stopped coming: it is asked for once more from its last picture, and carries on if there is more
        .onReceive(player.stopped) { at in
            guard recorded, pausedAt == nil else { return }
            let from = Date(timeIntervalSince1970: at)
            lookWhen = from; carryOnFrom = from
            // (a video about to be saved from this recording still belongs to it: its request number stays)
            if clipPlaying == nil { asked += 1 }
            startRecordingStream(playbackCamera, afterStop: true)
        }
        // Once this view's own picture is here the tile's is let go: many cameras serve only two or three viewers at a
        // time, and a phone on mobile data should not pay for a picture nobody can see. The tile connects again on return.
        .onReceive(player.recorderUnreachable) { request in
            guard request == asked, recorded, pausedAt == nil, fallback == nil,
                  !player.live, let paired = pairedRecording else { return }
            // Retain the request number: an in-progress marked clip belongs to this seek.
            fallback = paired
            fuller = false
            startRecordingStream(paired)
        }
        .onChange(of: player.live) { _, live in
            if live { lib.rest(cam) }
            if live, recorded { askedAt = Date() }            // the recording's clock runs from its first picture
        }
        // when a swipe brings the next camera, its view may already have put its own player here
        .onDisappear {
            asked += 1
            pip.detach()
            player.stop(); if Players.enlarged?() === player { Players.enlarged = nil; Players.enlargedCamera = nil }
            if yielded { Players.wall[cam.id]?.resume() }        // the tile takes its place at the camera back
        }
        // A camera with no room for another viewer: the tile behind this view gives up its place (it cannot be seen
        // from here), so this view gets the full picture and the sound.
        .onChange(of: player.full) { _, noRoom in
            guard noRoom, !yielded, !recorded, let w = Players.wall[cam.id], w !== player else { return }
            yielded = true
            w.yield()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { player.retry() }
        }
        .sheet(isPresented: $signing, onDismiss: { if !recorded { playLive() } }) { ChangeLoginForm(cam: current).environmentObject(lib).lockCovered() }
        .sheet(isPresented: $steering) { PTZSetupForm(cam: current) { steering = false }.environmentObject(lib).lockCovered() }
        .sheet(item: Binding(get: { recorderLogin.map { Named(id: $0) } }, set: { recorderLogin = $0?.id })) { h in
            NavigationStack {
                RecorderLoginScreen(host: h.id)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { recorderLogin = nil } } }
            }
            .environmentObject(lib).lockCovered()
        }
        #if DEVTOOLS
        .onReceive(NotificationCenter.default.publisher(for: DevTest.lookBackNote)) { n in
            guard let v = n.object as? Double else { return }
            if v > 0 { lookWhen = Date().addingTimeInterval(-v); playRecorded() } else if v == 0 { playLive() } else { skip(v + 100_000) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 13) { DevTest.say("enlarged \(cam.name) recorded=\(recorded) live=\(player.live) drawn=\(player.drawn) status=\(player.status)") }
        }
        .onReceive(NotificationCenter.default.publisher(for: DevTest.stepNote)) { n in if let by = n.object as? Int { step(by) } }
        .onReceive(NotificationCenter.default.publisher(for: DevTest.speedNote)) { n in
            guard let r = n.object as? Double else { return }
            setSpeed(r)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { let a = position(at: Date()).timeIntervalSince1970, d = player.drawn
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    DevTest.say(String(format: "speed asked=%g set=%g can=%@ live=%@ recorded=%@ served=%@ footage/s=%.2f pictures/s=%.1f behind=%.1f sound=%@", r, speed, "\(canVary)", "\(player.live)",
                                       "\(recorded)", player.served, (position(at: Date()).timeIntervalSince1970 - a) / 4, Double(player.drawn - d) / 4,
                                       Date().timeIntervalSince(position(at: Date())), player.soundNote))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DevTest.frameNote)) { n in
            guard let by = n.object as? Int else { return }
            let before = pausedAt?.timeIntervalSince1970 ?? player.shownAt ?? 0
            for _ in 0..<abs(by) { stepPicture(by > 0 ? 1 : -1) }
            DispatchQueue.main.asyncAfter(deadline: .now() + min(1.6, DevTest.frameGap * 0.8)) {
                let t = player.stepTime ?? 0
                DevTest.say(String(format: "frame step %d: at=%.3f moved=%+.3f busy=%@ paused=%@ note=%@", by, t, t - before, "\(player.stepBusy)", "\(pausedAt != nil)", player.stepNote))
            }
        }
        // `--dev-clip <seconds ago>,<length>`: marks that stretch and presses Save Clip, then says what came of it
        .onReceive(NotificationCenter.default.publisher(for: DevTest.clipNote)) { n in
            guard let v = n.object as? [Double], v.count == 2 else { return }
            let f = Date().timeIntervalSince1970 - v[0]
            marks.clear(); marks.markStart(f); marks.markEnd(f + v[1])
            saveClip()
            for wait in [6.0, v[1] + 25] {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { DevTest.say("clip after \(Int(wait)) s: fetching=\(clipFetching) playing=\(clipPlaying != nil) note=\(clipNote) words=\(clipWords)") }
            }
        }
        .onAppear { DevTest.say("enlarged opened \(cam.name) full=\(full)") }
        .onAppear { if DevTest.args.contains("--dev-enhance") { sound = true; enhanceOn = true; DispatchQueue.main.asyncAfter(deadline: .now() + 8) { enhancing = true } } }
        // `--dev-pip <seconds>`: presses the floating-window button that long after the view opened, and says what came of it
        .onAppear {
            if let t = DevTest.arg("--dev-pip").flatMap({ Double($0) }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { DevTest.say("pip: supported=\(PiP.supported) live=\(player.live)"); pip.toggle() }
                // `--dev-pip-buttons`: then the window's pause (6 s on), play (12 s on) and closing it (20 s on)
                if DevTest.args.contains("--dev-pip-buttons") {
                    func tell(_ what: String) { DevTest.say("pip \(what): phase=\(pip.state.phase) paused=\(pip.state.paused) live=\(player.live) drawn=\(player.drawn) app=\(UIApplication.shared.applicationState.rawValue)") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + t + 6) { pip.press(playing: false) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + t + 10) { tell("paused 4 s") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + t + 12) { pip.press(playing: true) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + t + 18) { tell("playing 6 s") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + t + 20) { pip.toggle() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + t + 25) { tell("closed 5 s") }
                }
                for w in [t + 4, t + 14, t + 24] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + w) {
                        DevTest.say("pip after \(Int(w - t)) s: phase=\(pip.state.phase) paused=\(pip.state.paused) live=\(player.live) drawn=\(player.drawn) app=\(UIApplication.shared.applicationState.rawValue) note=\(pip.note)")
                    }
                }
            }
        }
        .onAppear { if DevTest.args.contains("--dev-full") { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { full = true } } }
        #endif
    }

    /// The controls under (or beside) the picture. When a clip is begun they move up, so that the timeline with the
    /// clip's handles and the buttons under it are on screen together, whatever they were pushed down by.
    private func controlsScroll<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        let inside = content()
        return ScrollViewReader { p in
            ScrollView { inside }
                // what became of a clip is brought into view, as little as that takes
                .onChange(of: clipNote) { _, says in
                    if !says.isEmpty { DispatchQueue.main.async { withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .default) { p.scrollTo("clipNote") } } }
                }
                .onChange(of: marks.isEmpty) { _, none in if !none { withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .default) { p.scrollTo("timeline", anchor: .top) } } }
        }
    }

    private struct Named: Identifiable { let id: String }

    /// A round button that sits over the picture.
    private func round(_ icon: String, _ says: String, faint: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: icon).font(.title3.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxxLarge).foregroundStyle(.white.opacity(faint ? 0.8 : 1)).frame(width: 44, height: 44)
                .background(.black.opacity(faint ? 0.35 : 0.45), in: .circle).contentShape(.circle)
        }
            .accessibilityLabel(says).accessibilityShowsLargeContentViewer { Label(says, systemImage: icon) }
    }

    private var header: some View {
        // A narrow screen can have five round buttons here. They are drawn a little smaller and sit closer, each still
        // taking touches over the full 44 points, so the camera's name keeps the room it had with four.
        let tight = horizontal == .compact && PiP.supported
        let dot: CGFloat = tight ? 40 : 44
        return HStack(spacing: tight ? 2 : 12) {
            if !filling {
                Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: dot, height: dot).background(.white.opacity(0.12), in: .circle).frame(width: 44, height: 44).contentShape(.rect) }
                    .accessibilityLabel("Back to all cameras").accessibilityShowsLargeContentViewer { Label("Back to all cameras", systemImage: "chevron.down") }.keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(cam.name).font(.headline).lineLimit(2).minimumScaleFactor(0.7)
                let a = EnlargedScreen.about(cam)
                if !a.isEmpty { Text(a).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                if !streamWords.isEmpty {
                    Text(streamWords).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1).minimumScaleFactor(0.8)
                        .accessibilityLabel("Stream: \(streamWords)")
                }
            }
            .padding(.leading, tight ? 6 : 0)
            Spacer()
            if player.hasSound {
                Button { sound.toggle() } label: {
                    Image(systemName: sound ? "speaker.wave.2.fill" : "speaker.slash.fill").font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: dot, height: dot)
                        .background(sound ? AnyShapeStyle(Color.solidTint) : AnyShapeStyle(.white.opacity(0.12)), in: .circle).frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel(sound ? "Sound is on. Turn it off" : "Sound is off. Turn it on").accessibilityShowsLargeContentViewer { Label(sound ? "Sound is on. Turn it off" : "Sound is off. Turn it on", systemImage: sound ? "speaker.wave.2.fill" : "speaker.slash.fill") }
                if sound {
                    // the enhancer is switched like the speaker beside it; its amounts are on a button under the picture, which
                    // is there while it is on. The first time it is switched on the amounts are shown, so they are found.
                    Button {
                        enhanceOn.toggle()
                        if enhanceOn, !enhanceShown { enhanceShown = true; enhancing = true }
                    } label: {
                        Image(systemName: "waveform").font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: dot, height: dot)
                            .background(enhanceOn ? AnyShapeStyle(Color.solidTint) : AnyShapeStyle(.white.opacity(0.12)), in: .circle).frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .accessibilityLabel(enhanceOn ? "Sound enhancer is on. Turn it off" : "Sound enhancer is off. Turn it on").accessibilityShowsLargeContentViewer { Label(enhanceOn ? "Sound enhancer is on. Turn it off" : "Sound enhancer is off. Turn it on", systemImage: "waveform") }
                    .sheet(isPresented: $enhancing) {
                        ScrollView { EnhancerPanel(camera: cam.id.uuidString, name: cam.name) }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                            .presentationBackground(Color(uiColor: .secondarySystemBackground))
                    }
                }
            }
            if PiP.supported {
                Button { pip.toggle() } label: {
                    Image(systemName: pip.state.floating ? "pip.exit" : "pip.enter").font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: dot, height: dot)
                        .background(pip.state.floating ? AnyShapeStyle(Color.solidTint) : AnyShapeStyle(.white.opacity(0.12)), in: .circle).frame(width: 44, height: 44).contentShape(.rect)
                }
                .disabled(!player.live && !pip.state.floating)
                .accessibilityLabel(pip.state.floating ? "The camera is floating. Bring it back" : "Float the camera over other apps").accessibilityShowsLargeContentViewer { Label(pip.state.floating ? "The camera is floating. Bring it back" : "Float the camera over other apps", systemImage: pip.state.floating ? "pip.exit" : "pip.enter") }
                .accessibilityHint(player.live || pip.state.floating ? "" : "Available once the camera is playing.")
            }
            if !filling {
                Button { withAnimation { full = true; bare = false } } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: dot, height: dot).background(.white.opacity(0.12), in: .circle).frame(width: 44, height: 44).contentShape(.rect) }
                    .accessibilityLabel("Fill the screen with the picture").accessibilityShowsLargeContentViewer { Label("Fill the screen with the picture", systemImage: "arrow.up.left.and.arrow.down.right") }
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
        // a recording that has played to its end says so under the picture; only where that line is out of view
        // (the picture filling the screen) is it said over the picture
        if player.ended { return filling ? player.status : "" }
        if player.halted || !player.status.hasPrefix("Connecting") { return player.status }
        return "Asking the recorder for this time… If nothing appears, it has no footage from then, or cannot be reached."
    }

    private var video: some View {
        TileView(cam: cam, player: player, large: true, under: recorded ? nil : Players.wall[cam.id], waiting: waitingWords, paused: pausedAt != nil)
            .aspectRatio(16 / 9, contentMode: .fit)
            .background(GeometryReader { g in Color.clear.onAppear { shown = g.size }.onChange(of: g.size) { _, n in shown = n; moved = held(moved) } })
            .scaleEffect(zoom * pinch)
            .offset(held(CGSize(width: moved.width + drag.width, height: moved.height + drag.height)))
            // Touches are taken by the picture's own frame, not by the picture: zoomed, it is drawn larger than its
            // frame, and though the overflow is cut off from view it would still take the taps meant for the buttons
            // above and below it.
            .allowsHitTesting(false)
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if let t = player.clipSeconds {
                    Label(String(format: "REC %d:%02d", Int(t) / 60, Int(t) % 60), systemImage: "record.circle.fill").font(.caption.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(.white).padding(.horizontal, 9).padding(.vertical, 5).background(.red.opacity(0.85), in: .capsule).padding(10)
                        .accessibilityLabel("Saving a video")
                }
            }
            .overlay { Color.clear.contentShape(.rect) }
            .gesture(MagnifyGesture().onChanged { pinch = $0.magnification }.onEnded { _ in zoom = min(max(zoom * pinch, 1), 6); pinch = 1; withAnimation { moved = held(moved) } })
            // a zoomed picture is dragged about to see its other parts; at full size a pull downwards closes the view
            // and a swipe sideways moves to the next camera on the wall or the one before
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { drag = $0.translation }
                .onEnded { v in moved = held(CGSize(width: moved.width + v.translation.width, height: moved.height + v.translation.height)); drag = .zero },
                including: zoom * pinch > 1.01 ? .all : .subviews)
            .simultaneousGesture(DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { v in
                guard zoom * pinch <= 1.01 else { return }
                // the swipe is judged along the picture: a picture turned on its side takes its swipes turned too
                let along = turned ? v.translation.height : v.translation.width, down = turned ? -v.translation.width : v.translation.height
                if down > 110, abs(along) < 90 { dismiss() }
                else if abs(along) > 80, abs(down) < 70 { step(along < 0 ? 1 : -1) }
            })
            .onTapGesture(count: 2) { withAnimation { if zoom > 1 { zoom = 1; moved = .zero } else { zoom = 2.5 } } }
            .onTapGesture { if filling, !panel { withAnimation { bare.toggle() } } }
            .frame(maxWidth: .infinity)
            .accessibilityLabel(recorded ? "Recorded picture from \(cam.name)" : "Live picture from \(cam.name)")
            .accessibilityHint("Pinch or double tap to zoom. Swipe sideways for the next or previous camera. Pull down to go back")
            .accessibilityAction(.escape) { dismiss() }
            .accessibilityAction(named: "Next camera") { step(1) }
            .accessibilityAction(named: "Previous camera") { step(-1) }
    }

    /// One of the HD and SD buttons: the chosen one is filled in.
    @ViewBuilder private func streamButton(_ kind: String, _ label: String) -> some View {
        let on = (chosenHD ? "hd" : "sd") == kind
        let b = Button { pref = kind; swap() } label: { Text(label).fontWeight(.semibold).frame(minWidth: 44, minHeight: 34) }
        if on {
            b.buttonStyle(.borderedProminent).tint(Color.solidTint).accessibilityLabel(label).accessibilityAddTraits(.isSelected)
                .accessibilityHint("HD is the camera's full-quality stream. SD is its lighter one, which uses less data.")
        } else {
            b.buttonStyle(.bordered).accessibilityLabel(label)
                .accessibilityHint("HD is the camera's full-quality stream. SD is its lighter one, which uses less data.")
        }
    }

    @ViewBuilder private var controls: some View {
        VStack(spacing: 14) {
            if player.ended, recorded, pausedAt == nil {
                Label("This recording has played to its end.", systemImage: "stop.circle").font(.footnote).foregroundStyle(.secondary)
            }
            if !player.live, pausedAt == nil, !player.status.hasPrefix("Connecting"), !(recorded && player.ended) {
                // no picture: what can be done about it is offered here, not left to be guessed
                HStack(spacing: 10) {
                    Button { player.retry() } label: { Label("Try Again", systemImage: "arrow.clockwise") }.buttonStyle(.bordered)
                    if !recorded, player.halted, cam.mainURL == nil, cam.server == nil {
                        Button { signing = true } label: { Label("Change Login…", systemImage: "key") }.buttonStyle(.borderedProminent).tint(Color.solidTint)
                    }
                }
                .font(.footnote)
            }
            if recorded, fallback != nil {
                Label("Remote playback · Direct recorder unavailable", systemImage: "network")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if lighter, player.live {
                Label("Showing the lighter picture: the full-quality one is not arriving fast enough.", systemImage: "wifi.exclamationmark").font(.footnote).foregroundStyle(.yellow)
            }
            if fuller, player.live {
                Label("This recorder keeps no lighter footage, so its full-quality footage is playing.", systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
            }
            let swap = canSwap && pausedAt == nil, adjust = player.hasSound && sound && enhanceOn
            if swap || adjust {
                HStack(spacing: 10) {
                    if swap {
                        Text("Stream").font(.footnote).foregroundStyle(.secondary)
                        // two buttons and not a segmented picker: its unchosen half cannot be seen on black
                        streamButton("hd", "HD"); streamButton("sd", "SD")
                    }
                    Spacer(minLength: 0)
                    // the enhancer's amounts: here and not among the buttons above, where a fourth would crowd out the camera's name
                    if adjust {
                        Button { enhancing = true } label: {
                            Label("Adjust Sound", systemImage: "slider.horizontal.3").font(.subheadline.weight(.medium))
                                .padding(.horizontal, 14).frame(height: 44).background(.white.opacity(0.12), in: .capsule)
                        }
                        .accessibilityLabel("Adjust the sound enhancer")
                    }
                }
            }
            if !pip.note.isEmpty { Label(pip.note, systemImage: "pip").font(.footnote).foregroundStyle(.yellow) }
            if !player.trouble.isEmpty, player.live {
                Label(player.trouble, systemImage: "tortoise").font(.footnote).foregroundStyle(.yellow)
            }
            if !player.soundNote.isEmpty {
                Label(player.soundNote, systemImage: "speaker.slash").font(.footnote).foregroundStyle(.yellow)
            } else if recorded, player.live, !player.hasSound {
                // footage straight from a recorder that kept no sound for this camera: said, so that a silent phone is not blamed
                Label("This recording has no sound.", systemImage: "speaker.slash").font(.footnote).foregroundStyle(.secondary)
            }
            CaptureRow(cam: cam, player: player, paused: pausedAt != nil, speed: recorded && canVary ? speed : 1)
            if timelineFixture || lib.canLookBack(current) { lookBack }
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
            } else if cam.mainURL != nil, cam.server == nil, !Library.isDemo(cam), !recorded {
                // a stream added by its address can be given turn and zoom from here, where it would be used
                // (said quietly: most cameras added this way do not turn)
                Button { steering = true } label: { Label("Set Up Turn and Zoom…", systemImage: "arrow.up.and.down.and.arrow.left.and.right").frame(minHeight: 44) }
                    .buttonStyle(.borderless).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// How much of the recording the timeline shows, ending now.
    @AppStorage("lookRange") private var hours = 6
    @State private var scale: PlaybackScale = .overview
    /// The moment under the finger while the handle is being dragged.
    @State private var scrubbing: Date?
    /// The strip's stretch of time, held still while the handle is dragged.
    @State private var dragWindow: (begin: Date, end: Date)?
    /// The stretch of time an enlarged strip stays on while a clip is being marked, so that the two marks stand still
    /// under the finger while the recording plays (see `holdStrip`).
    @State private var stripHeld: (begin: Date, end: Date)?
    /// The clip mark being dragged, and where it was when it was taken hold of.
    @State private var trimming: ClipEdge?
    @State private var trimFrom = 0.0
    /// How far the finger had already gone when the mark was taken hold of: nothing, unless the other mark was being
    /// dragged until then.
    @State private var trimSlack: CGFloat = 0
    @State private var trimOther = false
    @GestureState private var gripStart = false
    @GestureState private var gripEnd = false
    @State private var scrubPreview: UIImage?
    @State private var scrubPreviewAt: Date?
    @State private var scrubPreviewWork: DispatchWorkItem?
    @State private var scrubPreviewRequest = UUID()
    /// Why looking back could not start, when it could not.
    @State private var lookNote = ""
    /// Where the server that keeps this camera's recording has footage of it (see `askFootage`), and which camera
    /// and span that was asked for.
    @State private var footage = [ClosedRange<Double>]()
    @State private var footageFor = ""
    /// The question about footage that is on its way, so that it is not sent twice.
    @State private var footageAsking = ""
    /// The narrowest a look-back button may be: it grows with the text size, so that words are never cut or run over a neighbour.
    @ScaledMetric(relativeTo: .footnote) private var cellMin: CGFloat = 92

    private var lookBack: some View {
        // buttons flow onto as many rows as the text size needs, and are never squeezed until their words break
        let flow = [GridItem(.adaptive(minimum: cellMin), spacing: 8)]
        return VStack(spacing: 12) {
            if recorded {
                Label("Enlarge the timeline to minutes", systemImage: "plus.magnifyingglass").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8).id("timeline").padding(.top, -8).padding(.bottom, -4).accessibilityHidden(true)
                Picker("Timeline zoom", selection: $scale) {
                    Text("Overview").tag(PlaybackScale.overview)
                    Text("10 min").tag(PlaybackScale.tenMinutes)
                    Text("5 min").tag(PlaybackScale.fiveMinutes)
                    Text("1 min").tag(PlaybackScale.minute)
                }
                .pickerStyle(.segmented)
                .accessibilityHint("Shows more or less time. The picture stays where it is")
            }
            timeline
            // Each of these does two things at a touch: the timeline shows that much time, and the picture goes back
            // that far and plays. (They are buttons, not a picker, so that touching the one already chosen acts too.)
            // side by side while they fit, one under another when the text is set large
            // (not while a clip is being marked: they would leave it, and the clip's own buttons need the room)
            if marks.isEmpty || !recorded {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { ForEach(EnlargedScreen.ranges, id: \.0) { h, label in rangeButton(h, label) } }
                    VStack(spacing: 8) { ForEach(EnlargedScreen.ranges, id: \.0) { h, label in rangeButton(h, label) } }
                }
            }
            if !lookNote.isEmpty { Label(lookNote, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.yellow).frame(maxWidth: .infinity, alignment: .leading) }
            if recorded {
                ViewThatFits(in: .horizontal) {
                    // (room is kept for the sign that a picture is being fetched, so that the row does not change under it)
                    HStack(spacing: 10) { liveButton; pauseButton; if canVary { speedMenu() }; Spacer(minLength: canVary && !player.stepBusy ? 28 : 0); if canVary { stepButtons } }
                    // a smaller phone: closer together and the speed without its symbol, still on one row
                    HStack(spacing: 6) { liveButton; pauseButton; if canVary { speedMenu(symbol: false) }; Spacer(minLength: canVary && !player.stepBusy ? 28 : 0); if canVary { stepButtons } }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) { liveButton; pauseButton; if canVary { speedMenu() } }
                        if canVary { stepButtons }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // the largest text sizes: no more than two on a row, so that no word is broken
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) { liveButton; pauseButton }
                        if canVary { speedMenu(); stepButtons }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if canVary, !player.stepNote.isEmpty {
                    Label(player.stepNote, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                // Equal jumps stand opposite one another: all on one row where they fit, else a row for each size of jump.
                let far = scale == .minute ? nil : scale == .overview ? 600 : 60
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        if let far { skipButton(-far) }
                        skipButton(-scale.step); skipButton(scale.step)
                        if let far { skipButton(far) }
                    }
                    VStack(spacing: 12) { skipPair(scale.step); if let far { skipPair(far) } }
                }
                clipRow
            }
            // an exact moment, further back than the timeline shows
            DisclosureGroup("Pick an Exact Time") {
                VStack(spacing: 8) {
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
                .padding(.top, 8)
            }
            .font(.footnote).tint(.white)
        }
        .padding(12).background(.white.opacity(0.07), in: .rect(cornerRadius: 14))
        // asked when the camera or the span shown changes, and again every minute while this is on screen
        .task(id: "\(playbackCamera.id) \(hours) \(scale) \(footageFrom())") {
            while !Task.isCancelled { askFootage(); try? await Task.sleep(nanoseconds: 60_000_000_000) }
        }
        .onChange(of: scale) { _, _ in endTrim(); scrubbing = nil; dragWindow = nil; holdStrip() }
        // a drag of a clip mark that the system took away (a call, a scroll) ends like one let go of
        .onChange(of: gripStart) { _, on in if !on { endTrim(.start) } }
        .onChange(of: gripEnd) { _, on in if !on { endTrim(.end) } }
        // Played faster than it was recorded, a recording catches up with the present. From there it is the live
        // picture, at the pace things happen: said as that, not left looking like a recording at speed.
        .task(id: recorded && speed > 1) {
            guard recorded, speed > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if recorded, speed > 1, pausedAt == nil, player.live, clipPlaying == nil, trimming == nil, scrubbing == nil, Date().timeIntervalSince(position(at: Date())) < 2.5 {
                    #if DEVTOOLS
                    DevTest.say(String(format: "caught up with the present at %gx: live picture", speed))
                    #endif
                    playLive(); return
                }
            }
        }
        .task(id: clipPlaying) { if let job = clipPlaying { await keepAsItPlays(job) } }
        // a clip saved as it plays can take ten minutes: the screen must not lock under it, which would end it early
        .onChange(of: clipPlaying != nil || clipFetching) { _, busy in holdScreen(busy) }
        .onDisappear { trimming = nil; scrubbing = nil; dragWindow = nil; holdScreen(false) }
    }

    // MARK: saving a stretch of the recording

    /// The marks for saving a stretch, and the saving itself. Start Here and End Here mark the moment now playing.
    private var clipRow: some View {
        let flow = [GridItem(.adaptive(minimum: cellMin * 1.45), spacing: 8)]      // wide enough for a picture and two words
        let busy = clipFetching || clipSaving || clipPlaying != nil
        return VStack(alignment: .leading, spacing: 8) {
            // (first, so that the buttons a mark brings with it do not come up under a finger on a length)
            Text("Clip length").font(.footnote).foregroundStyle(.secondary).padding(.bottom, -3).accessibilityHidden(true)
            lengthRow.disabled(busy)
            LazyVGrid(columns: flow, spacing: 8) {
                Button { mark(start: true) } label: { clipLabel("Start Here", "arrow.left.to.line") }
                    .accessibilityLabel("Start the clip here").accessibilityHint("Marks the moment now playing as the start of a clip to save")
                Button { mark(start: false) } label: { clipLabel("End Here", "arrow.right.to.line") }
                    .accessibilityLabel("End the clip here").accessibilityHint("Marks the moment now playing as the end of a clip to save")
                if marks.length != nil {
                    Button { saveClip() } label: { clipLabel("Save Clip", "square.and.arrow.down") }.buttonStyle(.borderedProminent).tint(Color.solidTint)
                        .accessibilityLabel("Save the clip to Photos")
                }
                if !marks.isEmpty {
                    Button { marks.clear(); clipNote = ""; holdStrip() } label: { clipLabel("Clear", "xmark") }.accessibilityLabel("Clear the clip marks")
                }
            }
            .buttonStyle(.bordered).font(.footnote).disabled(busy)
            if let f = marks.from, let t = marks.to { edgeRow(f, t).disabled(busy) }
            else if !clipWords.isEmpty { Text(clipWords).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
            if clipFetching {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Fetching the clip from your Camdwell server…").font(.footnote).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Cancel") { ServerLink.shared.cancelDownload() }.font(.footnote).buttonStyle(.bordered).accessibilityLabel("Cancel fetching the clip")
                }
            }
            if !clipNote.isEmpty { Text(clipNote).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).id("clipNote") }
            // nothing marked and nothing to say: what the buttons are for
            if marks.isEmpty, clipNote.isEmpty, clipFile == nil, !busy {
                Text("Mark a start and an end, or touch a length to make a clip that starts here.").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let f = clipFile, !busy { ShareLink(item: f) { Label("Share the Clip", systemImage: "square.and.arrow.up") }.font(.footnote).buttonStyle(.bordered) }
        }
    }

    private func clipLabel(_ title: String, _ icon: String) -> some View {
        Label(title, systemImage: icon).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 34)
    }

    /// The lengths a clip is most often wanted at, up to the ten minutes any recording can be saved at. One touch makes
    /// the clip that long, from its start mark or from the moment now playing.
    private static let lengths: [(Double, String)] = [(30, "30 s"), (60, "1 min"), (120, "2 min"), (300, "5 min"), (600, "10 min")]
    private var lengthRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { lengthButtons }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cellMin), spacing: 6)], spacing: 6) { lengthButtons }
        }
    }
    private var lengthButtons: some View {
        ForEach(EnlargedScreen.lengths, id: \.0) { n, label in
            let on = marks.length.map { abs($0 - n) < 0.5 } ?? false
            // (narrow sides, so that five stand side by side on a small phone)
            Button { setLength(n) } label: {
                Text(label).lineLimit(1).fixedSize().frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 4)
                    .background(on ? AnyShapeStyle(Color.solidTint) : AnyShapeStyle(.white.opacity(0.14)), in: .rect(cornerRadius: 10)).contentShape(.rect)
            }
            .buttonStyle(.plain).font(.footnote.weight(on ? .semibold : .regular))
            .accessibilityLabel("Make the clip \(ClipMarks.words(n)) long")
            .accessibilityInputLabels([ClipMarks.words(n), label, "Make the clip \(ClipMarks.words(n)) long"])
            .accessibilityHint(marks.isEmpty ? "The clip starts at the moment now playing" : "")
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    /// Where the clip starts and ends, each a button that goes there, and how long it is. With VoiceOver a swipe up or
    /// down moves that mark by a second, which is what dragging its handle does.
    private func edgeRow(_ f: Double, _ t: Double) -> some View {
        let length = Text(ClipMarks.words(t - f)).font(.footnote).foregroundStyle(.secondary).accessibilityLabel("The clip is \(ClipMarks.words(t - f)) long")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { edgeButton(.start, f); Text("to").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true); edgeButton(.end, t); Spacer(minLength: 4); length.lineLimit(1).fixedSize() }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { edgeButton(.start, f); Text("to").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true); edgeButton(.end, t) }
                length
            }
            VStack(alignment: .leading, spacing: 8) { edgeButton(.start, f, whole: false); edgeButton(.end, t, whole: false); length }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func edgeButton(_ edge: ClipEdge, _ at: Double, whole: Bool = true) -> some View {
        let words = EnlargedScreen.clock(Date(timeIntervalSince1970: at), now: Date())
        return Button { goToMark(edge) } label: { Text(words).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).fixedSize(horizontal: whole, vertical: false).frame(minHeight: 30) }
            .buttonStyle(.bordered).tint(.yellow).font(.footnote)
            .accessibilityLabel(edge == .start ? "Start of the clip" : "End of the clip").accessibilityValue(words)
            .accessibilityHint("Goes to that moment. Swipe up or down to move the mark by one second")
            .accessibilityAdjustableAction { way in move(edge, to: at + (way == .increment ? 1 : -1)); clipNote = "" }
            .accessibilityIdentifier(edge == .start ? "clipStart" : "clipEnd")
    }

    private func setLength(_ n: Double) {
        let playing = position(at: Date()).timeIntervalSince1970
        // marks left more than an hour away belong to something looked at before: the length is meant for what is seen now
        if let t = marks.from ?? marks.to, abs(t - playing) > 3600 { marks.clear() }
        marks.setLength(n, playing: playing, latest: Date().timeIntervalSince1970)
        clipNote = (marks.length ?? n) < n - 0.5 ? "The clip ends at the present moment, so it is shorter than the length you chose." : ""
        if scale == .overview { scale = .tenMinutes }
        holdStrip()
        Haptic.tap()
        UIAccessibility.post(notification: .announcement, argument: clipNote.isEmpty ? clipWords : clipWords + ". " + clipNote)
    }

    private func move(_ edge: ClipEdge, to t: Double) {
        if edge == .start { marks.moveStart(t) } else { marks.moveEnd(t, latest: Date().timeIntervalSince1970) }
    }

    /// Shows the picture at a mark. (Never the last moment before now, which would be the live picture.)
    private func goToMark(_ edge: ClipEdge) {
        guard let t = edge == .start ? marks.from : marks.to else { return }
        lookWhen = Date(timeIntervalSince1970: min(t, Date().timeIntervalSince1970 - 2))
        playRecorded()
        holdStrip(playing: lookWhen)        // (the player still answers with the picture before, for a moment)
    }

    /// Settles which stretch of time an enlarged strip stays on while a clip is being marked.
    private func holdStrip(playing: Date? = nil) {
        guard scale != .overview, !marks.isEmpty else { stripHeld = nil; return }
        let now = Date(), w = marks.window(span: scale.span(hours: hours), playing: (playing ?? position(at: now)).timeIntervalSince1970, now: now.timeIntervalSince1970)
        stripHeld = (Date(timeIntervalSince1970: w.begin), Date(timeIntervalSince1970: w.end))
    }

    /// A clip mark was let go of: the picture goes to it, and a mark left at the edge of the strip gets room again.
    /// (`of`: only when it is this mark that was held.) A mark that did not move leaves the picture as it is.
    private func endTrim(_ of: ClipEdge? = nil) {
        guard let edge = trimming, of == nil || of == edge else { return }
        trimming = nil
        trimOther = gripStart || gripEnd
        let w = dragWindow
        scrubPreviewWork?.cancel(); scrubPreviewWork = nil; scrubPreviewRequest = UUID()
        scrubbing = nil; dragWindow = nil; scrubPreview = nil; scrubPreviewAt = nil
        guard let t = edge == .start ? marks.from : marks.to, t != trimFrom else { return }
        goToMark(edge)
        UIAccessibility.post(notification: .announcement, argument: clipWords)
        if let w {
            let room = w.end.timeIntervalSince(w.begin) * 0.04, at = Date(timeIntervalSince1970: t)
            if at.timeIntervalSince(w.begin) > room, w.end.timeIntervalSince(at) > room { stripHeld = w }
        }
    }

    /// What is marked, in words: "Clip: 14:32:05 to 14:34:15 · 2 minutes 10 seconds".
    private var clipWords: String {
        let now = Date()
        func when(_ t: Double) -> String { EnlargedScreen.clock(Date(timeIntervalSince1970: t), now: now) }
        if let f = marks.from, let t = marks.to { return "Clip: \(when(f)) to \(when(t)) · \(ClipMarks.words(t - f))" }
        if let f = marks.from { return "The clip starts at \(when(f)). Go to where it should end and touch End Here." }
        if let t = marks.to { return "The clip ends at \(when(t)). Go to where it should start and touch Start Here." }
        return ""
    }

    private func mark(start: Bool) {
        let t = position(at: Date()).timeIntervalSince1970
        let fresh = marks.isEmpty
        if start { marks.markStart(t) } else { marks.markEnd(t) }
        clipNote = ""
        // the first mark enlarges the timeline: over hours, the handles of a clip of minutes would lie on one another
        if fresh, scale == .overview { scale = .tenMinutes }
        holdStrip()
        Haptic.tap()
        // said aloud too: for someone who cannot see the mark appear
        UIAccessibility.post(notification: .announcement, argument: clipWords)
    }

    /// Saves the marked stretch to Photos. A Camdwell server that has it in full quality hands it over as a file, which
    /// takes moments; any other recording is played from the start mark and kept as it arrives, up to the end mark.
    private func saveClip() {
        guard let f = marks.from, let t = marks.to else { clipNote = marks.problem(.played) ?? ""; return }
        if let p = marks.problem(.fetched) { clipNote = p; return }          // too short, or longer than either way allows
        clipNote = ""
        PhotoShelf.savedAt = Date()
        if let old = clipFile { try? FileManager.default.removeItem(at: old) }      // the last clip's own copy; Photos has it
        clipFile = nil
        guard let s = lib.lookBackServer(playbackCamera), let id = s.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            keepPlayed(from: f, to: t); return
        }
        clipFetching = true
        // a little time to finish if the app is left while the clip is on its way
        let grace = UIApplication.shared.beginBackgroundTask(withName: "clip", expirationHandler: nil)
        let finished = { UIApplication.shared.endBackgroundTask(grace) }
        let name = current.name.replacingOccurrences(of: "/", with: "-")
        DispatchQueue.global(qos: .userInitiated).async {
            // a server hands over its full-quality recording only; where it has none of this stretch, it is kept as it plays
            let r = ServerLink.shared.call(s.base, "/api/footage?from=\(Int(f) - 60)")
            let full = r.status == 200 ? FootageBand.spans(r.json, camera: s.id, kinds: ["full"]) : []
            guard ClipMarks.covered(full, from: f, to: t) else {
                // nothing at all where the clip starts: said now, rather than after waiting for a picture that cannot come
                let nothing = r.status == 200 && !FootageBand.spans(r.json, camera: s.id).contains { $0.lowerBound <= f + 2 && $0.upperBound >= f - 2 }
                DispatchQueue.main.async {
                    clipFetching = false; finished()
                    // The server index omits footage relayed from a paired recorder.
                    // On fallback, let the recorder answer for the marked interval.
                    if nothing && fallback == nil { clipNote = "Nothing was recorded at the start mark. Move it to a time that has a recording." } else { keepPlayed(from: f, to: t) }
                }
                return
            }
            let tmp = FileManager.default.temporaryDirectory
            let raw = tmp.appendingPathComponent("camdwell-clip-\(UUID().uuidString).mp4")
            if let why = ServerLink.shared.download(s.base, String(format: "/export/%@.mp4?from=%.3f&to=%.3f", id, f, t), to: raw) {
                DispatchQueue.main.async {
                    clipFetching = false; finished()
                    clipNote = why == ServerLink.calledOffWords ? "The clip was not fetched." : "The clip could not be fetched. " + why
                }
                return
            }
            let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let dest = tmp.appendingPathComponent("\(name) \(stamp.string(from: Date(timeIntervalSince1970: f))).mp4")
            Task {
                // made into an ordinary video file; if that cannot be done, the file as the server sent it is saved
                let tidy = await ClipTidy.ordinary(raw, to: dest)
                if tidy { try? FileManager.default.removeItem(at: raw) }
                let file = tidy ? dest : raw
                await MainActor.run {
                    clipFetching = false; clipFile = file; clipSaving = true
                    PhotoShelf.save(video: file) { clipSaving = false; finished(); if $0.hasPrefix("Saved") { Haptic.success() }; clipNote = "The clip is \(ClipMarks.words(t - f)) long, in full quality. " + $0 }
                    #if DEVTOOLS
                    DevTest.say("clip fetched \(file.lastPathComponent) bytes=\((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) tidy=\(file == dest)")
                    #endif
                }
            }
        }
    }

    /// Keeps the screen on while a clip is being saved, whatever "Keep the Screen On" says, and puts that back after.
    private func holdScreen(_ busy: Bool) {
        let d = UserDefaults.standard
        let usual = (d.object(forKey: "keepAwake") as? Bool ?? true) || d.bool(forKey: "monitorMode")
        UIApplication.shared.isIdleTimerDisabled = busy || usual
    }

    /// Plays the recording from the start mark and keeps it as it arrives; `keepAsItPlays` stops it at the end mark.
    private func keepPlayed(from f: Double, to t: Double) {
        if let p = marks.problem(.played) { clipNote = p; return }
        if player.clipSeconds != nil { clipNote = "A video is being saved already. Touch Stop to end it first."; return }
        lookWhen = Date(timeIntervalSince1970: f - 2)      // a little early: a file starts at the next complete picture
        speed = 1                                           // saved as it plays, so at the speed it was recorded
        playRecorded()
        guard lookNote.isEmpty else { return }
        clipPlaying = PlayedClip(from: Date(timeIntervalSince1970: f), to: Date(timeIntervalSince1970: t), asked: asked, again: false)
        clipNote = "Saving the clip as it plays. This takes about \(ClipMarks.words(t - f)) and stops by itself at the end mark. Touch Stop to end it sooner."
    }

    /// Keeps a stretch as it plays: starts once its first picture is on screen and stops at the end mark.
    private func keepAsItPlays(_ job: PlayedClip) async {
        player.prepareClipAudio(job.asked, active: true)
        defer { player.prepareClipAudio(job.asked, active: false) }
        var beganAt: Date?, quiet = 0, running = false
        let earliest = Date().addingTimeInterval(1), again = Date().addingTimeInterval(10), giveUp = Date().addingTimeInterval(25)
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            // The person went elsewhere in the recording, paused it or returned to live. That ended the video by itself,
            // and what was kept so far is saved and said by the row above (see `LivePlayer.interrupted`).
            guard asked == job.asked, recorded, pausedAt == nil else {
                clipPlaying = nil; clipNote = beganAt != nil ? "The clip was stopped before its end mark." : ""
                return
            }
            guard let began = beganAt else {
                if Date() > earliest, player.live, player.drawn > 0 { player.startClip(); beganAt = Date() }
                else if !job.again, Date() > again, !player.live {
                    // Nothing came. The recording may begin at the start mark itself, with nothing just before it:
                    // asked once more, from the mark exactly. (This job ends here; the new one takes over.)
                    lookWhen = job.from
                    playRecorded()
                    clipPlaying = lookNote.isEmpty ? PlayedClip(from: job.from, to: job.to, asked: asked, again: true) : nil
                    return
                }
                else if Date() > giveUp { clipPlaying = nil; clipNote = "The recording did not start playing, so nothing was saved."; return }
                continue
            }
            if player.clipSeconds != nil { running = true }
            else if Date().timeIntervalSince(began) > 1.5 {
                // stopped with the Stop button, or ended by itself at ten minutes: that saved it already. Never begun: said.
                clipPlaying = nil; clipNote = running ? "" : "The clip could not be started, so nothing was saved."; return
            }
            if position(at: Date()) >= job.to { endPlayed(began: true, ""); return }
            // the recording ran out before the end mark
            quiet = player.live ? 0 : quiet + 1
            if quiet > 40 { endPlayed(began: true, "The recording ended before the end mark. "); return }
        }
    }

    private func endPlayed(began: Bool, _ note: String) {
        clipPlaying = nil
        guard began else { clipNote = note + "Nothing was saved."; return }
        player.stopClip { url in
            guard let url else { clipNote = note + "Nothing was saved."; return }
            clipFile = url; clipSaving = true
            PhotoShelf.save(video: url) { clipSaving = false; if $0.hasPrefix("Saved") { Haptic.success() }; clipNote = note + $0 }
            #if DEVTOOLS
            DevTest.say("clip played \(url.lastPathComponent) bytes=\((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) note=\(note)")
            #endif
        }
    }

    private static let ranges = [(1, "1 hour"), (6, "6 hours"), (24, "24 hours")]
    private func rangeButton(_ h: Int, _ label: String) -> some View {
        Button { jumpBack(hours: h) } label: { Text(label).lineLimit(1).fixedSize().frame(maxWidth: .infinity, minHeight: 34) }
            .buttonStyle(.bordered).tint(scale == .overview && hours == h ? Color.accentColor : .gray).font(.footnote.weight(scale == .overview && hours == h ? .semibold : .regular))
            .accessibilityLabel("Look back \(label)")
            .accessibilityAddTraits(scale == .overview && hours == h ? .isSelected : [])
    }

    private func skipPair(_ amount: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { skipButton(-amount); skipButton(amount) }
            VStack(spacing: 8) { skipButton(-amount); skipButton(amount) }
        }
    }

    private func skipButton(_ seconds: Int) -> some View {
        let amount = abs(seconds)
        let label = amount >= 60 ? "\(amount / 60) min" : "\(amount) s"
        return Button { skip(Double(seconds)) } label: {
            Text((seconds < 0 ? "−" : "+") + label).lineLimit(1).fixedSize()
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.bordered).font(.footnote)
        .accessibilityLabel((seconds < 0 ? "Back " : "Forward ") + Duration.seconds(amount).formatted(.units(width: .wide)))
    }

    private func window(at now: Date) -> (begin: Date, end: Date) {
        let at = position(at: now)
        if scale != .overview, !marks.isEmpty, let h = stripHeld, at >= h.begin.addingTimeInterval(-1), at <= h.end.addingTimeInterval(1) { return h }
        return scale.window(hours: hours, position: at, now: now)
    }

    /// The yellow handle of a clip mark, in the lane under the strip. It hangs outside the clip, so that the two of a
    /// short clip do not cover each other, and is taken hold of without touching the white handle above it.
    private func clipHandle(_ edge: ClipEdge, _ t: Double, _ w: CGFloat, _ begin: Date, _ end: Date) -> some View {
        let span = end.timeIntervalSince(begin), x = w * CGFloat((t - begin.timeIntervalSince1970) / span), wide: CGFloat = 46
        return Image(systemName: edge == .start ? "arrow.left.to.line" : "arrow.right.to.line").font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
            .frame(width: wide - 4, height: 28)
            .background(.yellow, in: UnevenRoundedRectangle(topLeadingRadius: edge == .start ? 8 : 0, bottomLeadingRadius: 8, bottomTrailingRadius: 8, topTrailingRadius: edge == .start ? 0 : 8))
            .scaleEffect(trimming == edge ? 1.12 : 1, anchor: edge == .start ? .topTrailing : .topLeading)
            .frame(width: wide, height: 44, alignment: edge == .start ? .topTrailing : .topLeading)
            .contentShape(.rect)
            .offset(x: handleAt(edge, x, w, wide, begin, span))
            // measured on the screen, not on the handle, which moves along under the finger
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .updating(edge == .start ? $gripStart : $gripEnd) { _, on, _ in on = true }
                .onChanged { v in
                    if trimming == nil {
                        // up or down is a scroll that happened to begin on the handle
                        guard abs(v.translation.width) > abs(v.translation.height) else { return }
                        trimSlack = trimOther ? v.translation.width : 0; trimOther = false
                        trimming = edge; trimFrom = t; dragWindow = (begin, end); Haptic.tap()
                    }
                    guard trimming == edge else { return }
                    let to = trimFrom + Double((v.translation.width - trimSlack) / max(w, 1)) * span
                    move(edge, to: min(max(to.rounded(), begin.timeIntervalSince1970), end.timeIntervalSince1970))
                    clipNote = ""
                    if let m = edge == .start ? marks.from : marks.to {
                        let at = Date(timeIntervalSince1970: m)
                        if scrubbing != at { scrubbing = at; requestScrubPreview(at) }
                    }
                }
                .onEnded { _ in endTrim(edge) })
    }

    /// Where a handle is drawn: outside the clip and never off the strip; and beside the other one, not on it, when a
    /// short clip lies at an end of the strip.
    private func handleAt(_ edge: ClipEdge, _ x: CGFloat, _ w: CGFloat, _ wide: CGFloat, _ begin: Date, _ span: Double) -> CGFloat {
        guard let f = marks.from, let t = marks.to else { return edge == .start ? max(x - wide, 0) : min(x, w - wide) }
        func at(_ m: Double) -> CGFloat { w * CGFloat((m - begin.timeIntervalSince1970) / span) }
        var s = max(at(f) - wide, 0), e = min(at(t), w - wide)
        if e < s + wide { if s == 0 { e = wide } else { s = e - wide } }
        return edge == .start ? s : e
    }

    /// "14:32" (or "14:32:15" on the one-minute strip) under an enlarged strip's marks, without the AM or PM.
    private func tickWords(_ d: Date) -> String {
        let hm = Date.FormatStyle.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()
        return d.formatted(scale == .minute ? hm.second() : hm)
    }

    private var timeline: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            // while a finger is on the strip it stays where it was when the drag began, so the moment under the
            // finger is the moment it will go to
            let (begin, now) = dragWindow ?? window(at: t.date)
            let span = now.timeIntervalSince(begin)
            let atEnd = now.timeIntervalSince(t.date) > -0.5
            let at = scrubbing ?? (recorded ? position(at: t.date) : t.date)
            let isLive = scrubbing == nil && !recorded
            let fraction = min(max(at.timeIntervalSince(begin) / span, 0), 1)
            // enlarged to minutes, the strip is drawn larger too, with the time written under its marks
            let large = recorded && scale != .overview, bar: CGFloat = large ? 14 : 8
            VStack(spacing: 4) {
                VStack(spacing: 4) {
                    // (one under the other at the largest text sizes; never by how long the words are, which change under a drag)
                    (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())) {
                        // a picture stepped to is told apart from its neighbours by the hundredths of its second
                        Text(isLive ? "Live" : EnlargedScreen.clock(at, now: t.date, hundredths: scrubbing == nil && pausedAt != nil && player.stepTime != nil))
                            .font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                            .foregroundStyle(isLive ? Color.green : .white)
                        if !typeSize.isAccessibilitySize { Spacer() }
                        if let trimming { Text((trimming == .start ? "Clip start" : "Clip end") + (marks.length.map { " · " + ClipMarks.words($0) } ?? "")).font(.caption.weight(.semibold)).foregroundStyle(.yellow).lineLimit(1).minimumScaleFactor(0.7) }
                        else if scrubbing != nil { Text("Let go to see it").font(.caption).foregroundStyle(.secondary) }
                        else if pausedAt != nil { Label("Paused", systemImage: "pause.fill").font(.caption).foregroundStyle(.secondary) }
                        else if large, let n = marks.length { Text("Clip: " + ClipMarks.words(n)).font(.caption).foregroundStyle(.yellow).lineLimit(1).minimumScaleFactor(0.7) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if trimming == nil { scrubPicture(t.date) }
                    GeometryReader { g in
                        let w = g.size.width
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.14)).frame(height: bar)
                            // where the server has recordings of this camera: brighter stretches, and the breaks left dim
                            let parts = FootageBand.parts(footage, from: begin.timeIntervalSince1970, to: now.timeIntervalSince1970)
                            ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                                Rectangle().fill(.white.opacity(0.3)).frame(width: max(w * CGFloat(p.length), 1), height: bar).offset(x: w * CGFloat(p.start))
                            }
                            // an hour mark for a short span, three-hourly for a long one
                            ForEach(tickMarks(begin, now), id: \.self) { m in
                                Rectangle().fill(.white.opacity(0.3)).frame(width: 1, height: bar + (written(m) ? 14 : 6))
                                    .offset(x: w * CGFloat(m.timeIntervalSince(begin) / span))
                            }
                            // the colour up to the handle: over the recorded stretches only when the server says where they
                            // are, so a stretch with nothing recorded stays dim on both sides of the handle
                            // (coloured right up to the handle only when the server does not say where it has footage)
                            if footage.isEmpty {
                                Capsule().fill(.tint.opacity(0.5)).frame(width: max(w * CGFloat(fraction), 0), height: bar)
                            } else {
                                ForEach(Array(FootageBand.before(parts, upTo: fraction).enumerated()), id: \.offset) { _, p in
                                    Rectangle().fill(.tint.opacity(0.5)).frame(width: max(w * CGFloat(p.length), 1), height: bar).offset(x: w * CGFloat(p.start))
                                }
                            }
                            // the stretch marked for saving, or the one mark put down so far
                            if let b = marks.band(from: begin.timeIntervalSince1970, to: now.timeIntervalSince1970) {
                                Rectangle().fill(.yellow.opacity(0.85)).frame(width: max(w * CGFloat(b.length), 3), height: bar).offset(x: w * CGFloat(b.start))
                            } else if let x = marks.lone(from: begin.timeIntervalSince1970, to: now.timeIntervalSince1970) {
                                Rectangle().fill(.yellow).frame(width: 2, height: bar + 10).offset(x: max(w * CGFloat(x) - 1, 0))
                            }
                            // each mark's line runs down to its handle in the lane below
                            if large {
                                ForEach(edges(begin, now), id: \.0) { _, t in
                                    Rectangle().fill(.yellow).frame(width: 2, height: g.size.height / 2)
                                        .offset(x: min(max(w * CGFloat((t - begin.timeIntervalSince1970) / span) - 1, 0), w - 2), y: g.size.height / 4)
                                }
                            }
                            Circle().fill(isLive ? Color.green : Color.white).frame(width: 26, height: 26)
                                .shadow(radius: 2).offset(x: min(max(w * CGFloat(fraction) - 13, 0), w - 26))
                        }
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                        // a touch must move a little before it is a drag, so a scroll that starts on the strip changes nothing
                        .gesture(DragGesture(minimumDistance: 6)
                            .onChanged { v in
                                if dragWindow == nil { dragWindow = (begin, now) }
                                let target = scale.target(fraction: Double(v.location.x / max(w, 1)), begin: begin, end: now)
                                scrubbing = target
                                requestScrubPreview(target)
                            }
                            .onEnded { v in
                                let target = scale.target(fraction: Double(v.location.x / max(w, 1)), begin: begin, end: now)
                                scrubPreviewWork?.cancel(); scrubPreviewWork = nil; scrubPreviewRequest = UUID()
                                scrubbing = nil; dragWindow = nil; scrubPreview = nil; scrubPreviewAt = nil
                                go(to: target)
                            })
                        .simultaneousGesture(SpatialTapGesture().onEnded { v in go(to: scale.target(fraction: Double(v.location.x / max(w, 1)), begin: begin, end: now)) })
                    }
                    .frame(height: large ? 52 : 44)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(marks.length != nil ? "Recording timeline. " + clipWords : "Recording timeline")
                .accessibilityValue(isLive ? "Live" : EnlargedScreen.clock(at, now: t.date))
                .accessibilityHint("Swipe up or down to move by \(Duration.seconds(scale.step).formatted(.units(width: .wide)))")
                .accessibilityAdjustableAction { dir in skip(Double(dir == .increment ? scale.step : -scale.step)) }
                .accessibilityFocused($timelineFocused)
                if large, !edges(begin, now).isEmpty {
                    GeometryReader { g in
                        ZStack(alignment: .topLeading) {
                            ForEach(edges(begin, now), id: \.0) { edge, t in clipHandle(edge, t, g.size.width, begin, now) }
                        }
                    }
                    .frame(height: 44).padding(.top, -4).padding(.bottom, -8)
                    .disabled(clipFetching || clipSaving || clipPlaying != nil)
                    .accessibilityHidden(true)          // VoiceOver moves a mark with the times under the buttons
                }
                if large {
                    GeometryReader { g in
                        ForEach(tickMarks(begin, now).filter(written), id: \.self) { m in
                            let x = g.size.width * CGFloat(m.timeIntervalSince(begin) / span)
                            if x > 14, x < g.size.width - 14 { Text(tickWords(m)).font(.caption2).monospacedDigit().foregroundStyle(.secondary).fixedSize().position(x: x, y: 8) }
                        }
                    }
                    .frame(height: 16).dynamicTypeSize(...DynamicTypeSize.large).accessibilityHidden(true)
                }
                // (an enlarged strip has the times written under its marks instead)
                // (below the strip while a clip's handle is held, which would otherwise be pushed from under the finger)
                if trimming != nil { scrubPicture(t.date) }
                if !large || atEnd || !footage.isEmpty {
                    HStack {
                        if !large { Text(endpoint(begin, t.date)).font(.caption2).foregroundStyle(.secondary) }
                        Spacer()
                        if !footage.isEmpty { Text("Brighter where there is a recording").font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7); Spacer() }
                        Text(atEnd ? "Now" : large ? "" : endpoint(now, t.date)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// The recorded picture at the moment under the finger, small.
    @ViewBuilder private func scrubPicture(_ now: Date) -> some View {
        if scrubbing != nil, let scrubPreview {
            HStack(spacing: 10) {
                Image(uiImage: scrubPreview).resizable().scaledToFit()
                    .frame(maxWidth: 180, maxHeight: 102).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Recorded preview").font(.caption.weight(.semibold))
                    if let scrubPreviewAt { Text(EnlargedScreen.clock(scrubPreviewAt, now: now)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .transition(.opacity)
        }
    }

    /// The clip marks that lie on the stretch of time shown.
    private func edges(_ begin: Date, _ end: Date) -> [(ClipEdge, Double)] {
        [(ClipEdge.start, marks.from), (.end, marks.to)].compactMap { e, t in
            guard let t, t >= begin.timeIntervalSince1970 - 1, t <= end.timeIntervalSince1970 + 1 else { return nil }
            return (e, t)
        }
    }

    /// Whether an enlarged strip has the time written under this mark.
    private func written(_ m: Date) -> Bool {
        guard let every = scale.marks?.written else { return false }
        return m.timeIntervalSince1970.truncatingRemainder(dividingBy: every) == 0
    }

    private func endpoint(_ time: Date, _ now: Date) -> String {
        scale == .overview ? Self.short(time, now: now) : Self.clock(time, now: now)
    }

    private func tickMarks(_ begin: Date, _ end: Date) -> [Date] {
        guard let interval = scale.marks?.every else { return Self.marks(from: begin, to: end, every: hours > 6 ? 3 : 1) }
        let first = ceil(begin.timeIntervalSince1970 / interval) * interval
        return stride(from: first, through: end.timeIntervalSince1970, by: interval).map { Date(timeIntervalSince1970: $0) }
    }

    /// Requests one recorded still after the finger settles briefly, so a long drag does not flood the server.
    private func requestScrubPreview(_ at: Date) {
        scrubPreviewWork?.cancel()
        // An answer still on its way is for a moment the finger has left: it is not shown (a cancelled request that
        // had already started would otherwise put its picture over a stretch with no recording).
        let requestID = UUID()
        scrubPreviewRequest = requestID
        func clear() { scrubPreview = nil; scrubPreviewAt = nil }
        guard let server = lib.lookBackServer(current) else { clear(); return }
        let second = at.timeIntervalSince1970
        if !footage.isEmpty, !footage.contains(where: { $0.contains(second) }) { clear(); return }
        // the picture before stays, under its own time, until the next arrives: no blink while the finger moves
        let base = server.base
        let id = server.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? server.id
        let work = DispatchWorkItem {
            let bytes = ServerLink.shared.image(base, "/preview/\(id).jpg?t=\(Int(second))")
            DispatchQueue.main.async {
                guard scrubPreviewRequest == requestID, scrubbing != nil else { return }
                scrubPreview = bytes.flatMap(UIImage.init(data:))
                scrubPreviewAt = bytes == nil ? nil : at
            }
        }
        scrubPreviewWork = work
        Self.scrubPreviewQueue.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    /// How long the picture may stand still, in seconds, while a recording carries on from the exact picture held.
    static let longestStandstill = 1.0
    /// "14:32:05", with the day when it is not today. `hundredths`: "14:32:05.48", which tells a picture stepped to
    /// apart from its neighbours (written the way the place writes its time: "2:32:05.48 PM").
    static func clock(_ d: Date, now: Date, hundredths: Bool = false) -> String {
        let today = Calendar.current.isDate(d, inSameDayAs: now)
        if hundredths {
            return today ? d.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(2)))
                : d.formatted(.dateTime.day().month(.abbreviated).hour().minute().second().secondFraction(.fractional(2)))
        }
        return today ? d.formatted(date: .omitted, time: .standard) : d.formatted(.dateTime.day().month(.abbreviated).hour().minute().second())
    }

    /// "14:32", with the day when it is not today.
    static func short(_ d: Date, now: Date) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? d.formatted(date: .omitted, time: .shortened)
            : d.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    /// The whole hours (or every few hours) between two moments.
    static func marks(from a: Date, to b: Date, every h: Int) -> [Date] {
        let cal = Calendar.current
        var c = cal.dateComponents([.year, .month, .day, .hour], from: a)
        c.hour = (c.hour ?? 0) / h * h
        guard var d = cal.date(from: c) else { return [] }
        var out = [Date]()
        while d <= b { if d >= a { out.append(d) }; d = d.addingTimeInterval(Double(h) * 3600) }
        return out
    }
    private var liveButton: some View {
        Button {
            playLive()
            // the button is gone once the camera is live: VoiceOver (or Switch Control) moves to the timeline, which then reads "Live"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { timelineFocused = true }
        } label: { Label("Live", systemImage: "dot.radiowaves.left.and.right").lineLimit(1).fixedSize() }.buttonStyle(.borderedProminent).tint(Color.solidTint)
    }
    private var pauseButton: some View {
        Button { if pausedAt == nil { pause() } else { resume() } } label: { Image(systemName: pausedAt == nil ? "pause.fill" : "play.fill").frame(minWidth: 22, minHeight: 22) }
            .buttonStyle(.bordered).accessibilityLabel(pausedAt == nil ? "Pause the recording" : "Play the recording on")
    }
    /// A video is being saved as the recording plays: the speed stays as it is and the recording is not stepped through.
    private var clipBusy: Bool { clipPlaying != nil || player.clipSeconds != nil }
    /// Whether the recording playing can go faster or slower and be stepped through: one a Camdwell server plays itself.
    private var canVary: Bool { timelineFixture || lib.variableSpeed(playbackCamera) }

    private func speedMenu(symbol: Bool = true) -> some View {
        Menu {
            // sound has one speed: said where the speed is chosen, not found out afterwards
            Section("Sound plays at 1× only") {
                Picker("Speed", selection: Binding(get: { speed }, set: { setSpeed($0) })) {
                    ForEach(PlaybackSpeed.choices, id: \.self) { s in Text(s == 1 ? "1× · Normal" : PlaybackSpeed.label(s)).tag(s) }
                }
            }
        } label: {
            Group { if symbol { Label(PlaybackSpeed.label(speed), systemImage: "speedometer") } else { Text(PlaybackSpeed.label(speed)) } }
                .monospacedDigit().lineLimit(1).fixedSize()
        }
        .buttonStyle(.bordered).disabled(clipBusy)
        .accessibilityLabel("Playback speed").accessibilityValue(PlaybackSpeed.spoken(speed))
        .accessibilityHint(clipBusy ? "Not while a video is being saved." : "Slower or faster than it was recorded.")
        .accessibilityIdentifier("playbackSpeed")
    }

    /// One picture back, one picture forward. Holding a button keeps stepping.
    private var stepButtons: some View {
        HStack(spacing: 8) {
            if player.stepBusy { ProgressView().controlSize(.small).accessibilityLabel("Fetching the picture") }
            Button { stepPicture(-1) } label: { Image(systemName: "backward.frame.fill").frame(minWidth: 22, minHeight: 22) }
                .accessibilityLabel("Back one picture").accessibilityHint(stepHint).accessibilityIdentifier("stepBack")
            Button { stepPicture(1) } label: { Image(systemName: "forward.frame.fill").frame(minWidth: 22, minHeight: 22) }
                .accessibilityLabel("Forward one picture").accessibilityHint(stepHint).accessibilityIdentifier("stepForward")
        }
        .buttonStyle(.bordered).buttonRepeatBehavior(.enabled).disabled(clipBusy)
    }
    private var stepHint: String {
        clipBusy ? "Not while a video is being saved." : pausedAt == nil ? "Holds the recording, then moves one picture." : ""
    }

    /// The moment the recording on screen was made: a clock that runs with the footage.
    private var playingFrom: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            Text(position(at: t.date).formatted(date: .abbreviated, time: .standard)).font(.footnote).monospacedDigit().foregroundStyle(.secondary).lineLimit(2)
                .accessibilityLabel("Recorded " + position(at: t.date).formatted(date: .abbreviated, time: .shortened))
        }
    }
    private var picker: some View { DatePicker("Time to look back to", selection: $lookWhen, in: ...Date()).labelsHidden() }
    // its own tint: the white one of the section around it would make it white on white
    private var playButton: some View { Button("Play") { playRecorded() }.buttonStyle(.borderedProminent).tint(Color.solidTint) }

    /// Where in the recording the picture is at a given moment.
    private func position(at now: Date) -> Date {
        if let p = pausedAt { return p }
        if !recorded { return now }         // live: the present (lookWhen is whenever it was last looked back to)
        // a recording that has played to its end stays at its last picture
        if player.ended, let t = player.shownAt { return Date(timeIntervalSince1970: t) }
        guard player.live else { return lookWhen }
        // a server's recording says when each of its pictures was recorded: exact at any speed, and when the link is slow
        if let t = player.shownAt { return Date(timeIntervalSince1970: t) }
        return lookWhen.addingTimeInterval(now.timeIntervalSince(askedAt) * (canVary ? speed : 1))
    }

    /// The small print under the name: what the camera is and where it is reached.
    static func about(_ cam: SavedCamera) -> String {
        let what = [cam.maker, cam.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let place = cam.server != nil ? "through " + cam.ip : cam.mainURL == nil ? cam.ip : (cam.nvrHost.map { "recorder " + $0 } ?? "")
        return [what, place].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // UI tests only: the demo has no recorder. Keep its picture on screen while
    // exercising the same controls and recording clock without any network access.
    private var timelineFixture: Bool {
        #if DEVTOOLS
        Library.isDemo(current) && DevTest.args.contains("--dev-timeline")
        #else
        false
        #endif
    }

    /// Only use a recording-capable camera already paired to this exact
    /// endpoint. ServerStream obtains its own login from ServerLink.
    private var pairedRecording: SavedCamera? {
        let source = current
        guard source.server == nil, let base = source.recServer, let id = source.recID,
              let paired = lib.cameras.first(where: {
                  $0.server == base && $0.serverID == id && $0.serverRecords == true
              }), PlaybackFallback.validEndpoint(base, cameraID: id),
              ServerLink.shared.account(base) != nil else { return nil }
        return paired
    }

    private func playRecorded() {
        #if DEVTOOLS
        if timelineFixture {
            carryOnFrom = nil
            recorded = true
            pausedAt = nil
            askedAt = Date()
            if let (url, c) = lib.stream(current, main: wantHD) { player.play(url, c) }
            return
        }
        #endif
        // until HD or SD has been chosen, the source plays what it would by itself
        asked += 1
        startRecordingStream(playbackCamera)
    }

    /// `afterStop`: this recording stopped coming, and is asked for once more from its last picture (see
    /// `LivePlayer.stopped`). A paired server that had been playing it in a recorder's place is then not given up
    /// on when it sends no picture: it is asked like any other server.
    private func startRecordingStream(_ source: SavedCamera, afterStop: Bool = false) {
        let light = !pref.isEmpty && !wantHD && lib.twoRecorded(source)
        guard let (asked0, c) = lib.lookBack(source, from: lookWhen, main: pref.isEmpty ? nil : !light) else {
            carryOnFrom = nil
            if afterStop { player.stop(keepPicture: true) }     // nothing is coming any more, and nothing will be asked
            lookNote = current.nvrHost != nil && !lib.canLookBack(current) ? "Looking back needs this camera's recorder login, which is not saved on this device."
                : "This camera has no recorder to look back through, or its recording cannot be asked for that time."
            return
        }
        lookNote = ""
        recorded = true; lighter = false; fuller = false; askedAt = Date(); pausedAt = nil
        let direct = asked0.scheme == "rtsp"
        // a recording the server plays itself is asked for at the speed chosen; anything else plays at its own pace
        let varies = asked0.path.hasPrefix("/play/") && lib.variableSpeed(source)
        if !varies, speed != 1 { speed = 1 }
        var url = varies ? PlaybackSpeed.url(asked0, rate: speed) : asked0
        // Carrying on from a held picture: the server is asked for the moment to the thousandth, and what it sends
        // before that moment is not shown. A server sends the first second of footage at once and the rest at the
        // speed asked for, so the picture would stand still while the stretch before arrives: that is only done when
        // the wait is short. Otherwise the stretch from the complete picture before is played again, as it always was.
        let from = carryOnFrom; carryOnFrom = nil
        var showFrom: Double?
        // (A recording that stopped coming is asked for exactly however long that wait: its last picture is on
        // screen, and nothing before it is to be seen again.)
        if varies || afterStop, asked0.path.hasPrefix("/play/"), let from, let lead = player.leadIn(to: from.timeIntervalSince1970),
           afterStop || lead / speed - 1 <= EnlargedScreen.longestStandstill,
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = (parts.queryItems ?? []).map { $0.name == "t" ? URLQueryItem(name: "t", value: String(format: "%.3f", from.timeIntervalSince1970)) : $0 }
            if let exact = parts.url { url = exact; showFrom = from.timeIntervalSince1970 }
        }
        #if DEVTOOLS
        DevTest.say("playback route=\(direct ? "direct" : (fallback != nil ? "fallback" : "server")) request=\(asked) timestamp=\(Int(lookWhen.timeIntervalSince1970))")
        #endif
        player.play(url, c, recorderRequest: direct ? asked : nil, usingFallback: fallback != nil && !afterStop, showFrom: showFrom, afterStop: afterStop)
        // A recorder asked for lighter footage it does not keep sends nothing: after a fair wait its full-quality
        // footage is played, and it is not asked for the lighter again. (A Camdwell server does this itself.)
        guard light, url.scheme == "rtsp" else { return }
        let mine = asked
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak player] in
            guard let player, mine == asked, recorded, pausedAt == nil, fallback == nil, !player.halted, !player.full, player.drawn == 0, let (full, c) = lib.lookBack(playbackCamera, from: lookWhen, main: true) else { return }
            if let host = current.nvrHost { StreamChoice.noteNoLighter(host) }
            fuller = true
            player.play(full, c, recorderRequest: mine)
        }
    }

    /// Asks the server that keeps this camera's recording where it has footage, for the timeline to show. A camera
    /// that looks back another way (straight through its recorder) shows none, and nor does an older server that
    /// does not say.
    private func askFootage() {
        let from = footageFrom()
        let key = "\(playbackCamera.id) \(hours) \(scale) \(from)"
        // a new camera or span starts blank; the same one moved along keeps its band until the answer comes
        if !footageFor.hasPrefix("\(playbackCamera.id) \(hours) \(scale) ") { footage = [] }
        footageFor = key
        guard let s = lib.lookBackServer(playbackCamera) else { return }
        // a server reads through its recording the first time it is asked, which can take minutes: the answer is
        // waited for, and the minute's tick does not send the same question after it
        guard footageAsking != key else { return }
        footageAsking = key
        DispatchQueue.global(qos: .utility).async {
            let r = ServerLink.shared.callPatiently(s.base, "/api/footage?from=\(from)")
            let spans = r.status == 200 ? FootageBand.spans(r.json, camera: s.id) : nil
            DispatchQueue.main.async {
                if footageAsking == key { footageAsking = "" }
                if let spans, footageFor == key { footage = spans }
            }
        }
    }

    /// From when to ask the server where it has footage: the start of the stretch shown, a little before, in whole
    /// quarter hours so that it is not asked again every second while the recording plays.
    private func footageFrom() -> Int {
        let b = Int(window(at: Date()).begin.timeIntervalSince1970) - 600
        return b - (b % 900 + 900) % 900
    }

    /// One of the range buttons: the timeline shows that many hours, and the picture goes back that far and plays.
    /// It starts a little inside the range (a recorder set to keep a day has often just let the far end go), which
    /// also puts the handle where it can be seen and dragged.
    private func jumpBack(hours h: Int) {
        scale = .overview
        hours = h
        let span = TimeInterval(h) * 3600
        lookWhen = Date().addingTimeInterval(-span + min(600, span / 50))
        playRecorded()
    }

    private func playLive() {
        fallback = nil
        trimming = nil
        scale = .overview
        recorded = false; pausedAt = nil; lighter = false; fuller = false; asked += 1
        speed = 1; carryOnFrom = nil
        if let (url, c) = lib.stream(current, main: wantHD) { player.play(url, c, askKey: lib.keyAsk(current, main: wantHD)) }
        else { player.halt("This camera's login is not saved on this device. Change its login to type it again.") }
        // A camera on a slow link may never get a complete full-quality picture through: after a fair wait, stay on its lighter one.
        let mine = asked
        guard wantHD else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak player] in
            guard let player, mine == asked, !recorded, player.drawn == 0, !player.halted, let (url, c) = lib.stream(current, main: false), url != lib.stream(current, main: true)?.0 else { return }
            lighter = true
            player.play(url, c)
        }
    }

    /// Commit a timeline seek only on tap or release.
    private func go(to: Date) {
        if scale.returnsToLive(to, now: Date(), skipping: false) { playLive() } else { lookWhen = to; playRecorded() }
    }

    /// The HD or SD button: the other stream of what is on screen, a recording from where its picture has got to.
    private func swap() {
        if recorded { lookWhen = position(at: Date()); playRecorded() } else { playLive() }
    }

    private func pause() {
        pausedAt = position(at: Date())
        player.stop(keepPicture: true)
    }

    /// Plays the recording slower or faster. Playing, it carries on from where the picture is; held, the speed is
    /// taken up when it plays on.
    private func setSpeed(_ to: Double) {
        let to = PlaybackSpeed.nearest(to)
        guard recorded, canVary, !clipBusy, to != speed else { return }
        let at = position(at: Date())
        speed = to
        Haptic.tap()
        if pausedAt == nil { lookWhen = at; carryOnFrom = at; playRecorded() }
    }

    /// One picture forward (1) or back (-1) in a recording the server plays itself. A recording that is playing is
    /// held first, at the picture on screen.
    private func stepPicture(_ by: Int) {
        guard recorded, canVary, !clipBusy else { return }
        let at = position(at: Date())
        #if DEVTOOLS
        if timelineFixture {                    // UI tests: no server behind the demo, the clock alone moves
            if pausedAt == nil { player.stop(keepPicture: true) }
            pausedAt = at.addingTimeInterval(Double(by) / 25)
            return
        }
        #endif
        let source = playbackCamera
        let light = !pref.isEmpty && !wantHD && lib.twoRecorded(source)
        guard let (url, _) = lib.lookBack(source, from: at, main: pref.isEmpty ? nil : !light), url.path.hasPrefix("/play/") else { return }
        if pausedAt == nil { pausedAt = at }
        player.step(by, in: url, at: at.timeIntervalSince1970)
    }

    private func resume() {
        guard let p = pausedAt else { return }
        lookWhen = p
        carryOnFrom = p
        playRecorded()
    }

    /// Jumps within the recording, from where the picture is now. Going past the present returns to the live picture.
    private func skip(_ seconds: Double) {
        let now = Date()
        let at = position(at: now).addingTimeInterval(seconds)
        if scale.returnsToLive(at, now: now, skipping: true) { playLive(); return }
        lookWhen = at
        playRecorded()
    }
}

/// The two ends of a clip being marked.
enum ClipEdge { case start, end }

/// On-screen controls for a camera that can turn and zoom. Hold a button to move; let go to stop.
struct PhonePTZPad: View {
    @EnvironmentObject var lib: Library
    let cam: SavedCamera
    @StateObject private var ptz = PTZController()

    private func hold(_ pan: Double, _ tilt: Double, _ zoom: Double, _ icon: String, _ what: String) -> some View {
        Image(systemName: icon).font(.system(size: 20, weight: .bold)).frame(width: 54, height: 54)
            .background(.white.opacity(0.14), in: .rect(cornerRadius: 10)).contentShape(.rect)
            // "pressing" turns false however the touch ends, also when the screen takes it away for a scroll or an edge
            // swipe: the camera is always told to stop
            .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 80, perform: {}) { down in
                if down { Haptic.tap(); ptz.move(pan: pan, tilt: tilt, zoom: zoom) } else { ptz.stop() }
            }
            .accessibilityLabel(what).accessibilityHint("Hold to move, let go to stop").accessibilityAddTraits(.isButton)
            // VoiceOver cannot hold a touch: this moves the camera for a moment and then stops it
            .accessibilityAction(named: "Nudge") {
                ptz.move(pan: pan, tilt: tilt, zoom: zoom)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { ptz.stop() }
            }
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
                } label: { Label("Saved Views", systemImage: "scope").padding(.horizontal, 14).frame(minHeight: 44).background(.white.opacity(0.14), in: .capsule) }
            }
            if !ptz.note.isEmpty { Text(ptz.note).font(.caption).foregroundStyle(.orange) }
        }
        .padding(12).background(.white.opacity(0.07), in: .rect(cornerRadius: 14))
        .onAppear { ptz.attach(cam, lib.ptzLogin(cam), twin: lib.serverTwin(of: cam)) }
        .onDisappear { ptz.stop() }
    }
}

/// A stretch of a recording being kept as it plays: where it ends, and which stream it is.
struct PlayedClip: Equatable {
    let from: Date
    let to: Date
    let asked: Int
    /// It has been asked for a second time, from the start mark exactly.
    let again: Bool
}
