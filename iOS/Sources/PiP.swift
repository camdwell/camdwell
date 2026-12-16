import SwiftUI
import AVKit
import AVFoundation
import CamKit

/// A camera in a floating window (picture in picture): the small window that stays on screen over other apps. One
/// belongs to each large view; the window shows that view's own picture, and its sound when the speaker is on.
/// Used on the main thread only.
final class PiP: NSObject, ObservableObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    /// Whether this device can float a picture at all (the button is not shown where it cannot).
    static var supported: Bool {
        #if DEVTOOLS
        // `--dev-pip-show`: the button is drawn where the device cannot float (an iPhone simulator), to look at the layout
        if DevTest.args.contains("--dev-pip-show") { return true }
        #endif
        return AVPictureInPictureController.isPictureInPictureSupported()
    }
    /// The large view's, for the app to ask as it leaves the front (see `Away`).
    static weak var current: PiP?

    @Published private(set) var state = FloatState()
    /// Why the window did not come up, in words; empty when there is nothing to say.
    @Published var note = ""
    /// The window's play and pause button was pressed (true: play). The large view stops and starts its stream.
    var onPlaying: ((Bool) -> Void)?

    private weak var layer: AVSampleBufferDisplayLayer?
    private var controller: AVPictureInPictureController?
    private var watch: NSKeyValueObservation?
    /// The button was pressed before the system was ready: the window starts as soon as it is.
    private var wanted = false
    /// Goes up with every press, so that waits begun by an earlier press do nothing.
    private var asked = 0
    /// Set when the window is to start by itself as the app is left.
    private(set) var auto = false
    /// The app has been left since this picture was shown: on return a floating window comes back in.
    var away = false

    /// Ends a floating window, putting the picture back in the app.
    func bringBack() {
        if let c = controller, c.isPictureInPictureActive { c.stopPictureInPicture() }
    }

    /// Tells this which picture may float. `auto`: it floats by itself when the app is left with it on screen.
    ///
    /// The system is only told about the picture (`ready`) when it is meant to float: with `auto` on, or once the
    /// button is pressed. A picture the system knows about can float by itself as the app is left, whatever
    /// `canStartPictureInPictureAutomaticallyFromInline` says (seen on iPadOS 27), and that must never happen to
    /// someone who did not ask for it.
    func attach(_ layer: AVSampleBufferDisplayLayer, auto: Bool) {
        guard PiP.supported else { return }
        self.layer = layer
        self.auto = auto
        PiP.current = self
        if auto { ready() } else if !state.floating, !wanted { unready() }
    }

    private func ready() {
        guard controller == nil, let layer else { controller?.canStartPictureInPictureAutomaticallyFromInline = auto; return }
        // The system floats a picture only for an app set up to play: the same setting the speaker button makes.
        // Mixed with others, so that music the person is listening to plays on.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        let c = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
        c.delegate = self
        c.requiresLinearPlayback = true          // a camera has no "15 seconds on": no skip buttons in the window
        c.canStartPictureInPictureAutomaticallyFromInline = auto
        controller = c
        watch = c.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] c, _ in
            #if DEVTOOLS
            DevTest.say("pip: possible=\(c.isPictureInPicturePossible)")
            #endif
            guard c.isPictureInPicturePossible else { return }
            DispatchQueue.main.async { self?.startIfWanted() }
        }
    }

    private func unready() {
        watch?.invalidate(); watch = nil
        controller = nil
        wanted = false
    }

    /// Asks the system to float the picture, if the button asked for that and it has not begun. `wanted` stays set
    /// until the system says the window is coming (or cannot), because a request made too early is simply ignored.
    private func startIfWanted() {
        guard wanted, state.phase == .off, let c = controller, c.isPictureInPicturePossible, !c.isPictureInPictureActive else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        c.startPictureInPicture()
    }

    /// The button: floats the picture, or brings a floating one back.
    func toggle() {
        guard PiP.supported else { return }
        note = ""
        if let c = controller, c.isPictureInPictureActive { c.stopPictureInPicture(); return }
        if wanted { return }                         // pressed twice: the first press is still being answered
        let fresh = controller == nil
        ready()
        wanted = true
        asked += 1
        let mine = asked
        #if DEVTOOLS
        DevTest.say("pip: pressed · fresh=\(fresh) possible=\(controller?.isPictureInPicturePossible == true)")
        #endif
        // The system needs a moment with a picture it has just been told about, and ignores a request made before
        // that: asked after a short wait, and again if nothing came of it.
        for wait in fresh ? [0.5, 1.5, 3.0] : [0, 1.0, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in if self?.asked == mine { self?.startIfWanted() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.asked == mine, self.wanted else { return }
            self.note = "The camera cannot float yet. Try again once it is playing."
            self.wanted = false
            self.settle()
        }
    }

    /// The large view is going: its window goes with it.
    func detach() {
        if let c = controller, c.isPictureInPictureActive { c.stopPictureInPicture() }
        unready()
        // what the large view asked to be told holds on to that view, which holds on to this: let it go
        onPlaying = nil
        if state != FloatState() { state = FloatState() }
        if PiP.current === self { PiP.current = nil }
    }

    /// The window has gone (or never came): unless it may float by itself, the system is told no more about the picture.
    private func settle() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.auto, !self.state.floating, !self.wanted else { return }
            self.unready()
        }
    }

    #if DEVTOOLS
    /// For the tests: the window's own buttons, which a test cannot press.
    func press(playing: Bool) { if let c = controller { pictureInPictureController(c, setPlaying: playing) } }
    #endif

    // MARK: the window comes and goes

    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        state.willStart()
        wanted = false
        #if DEVTOOLS
        DevTest.say("pip: will start · by itself allowed=\(c.canStartPictureInPictureAutomaticallyFromInline) auto=\(auto) app=\(UIApplication.shared.applicationState.rawValue)")
        #endif
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        state.didStart()
        #if DEVTOOLS
        DevTest.say("pip: started")
        #endif
    }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        state.failed()
        wanted = false
        note = "The camera could not float. Try again."
        settle()
        #if DEVTOOLS
        DevTest.say("pip: failed \(error.localizedDescription)")
        #endif
    }
    func pictureInPictureControllerWillStopPictureInPicture(_ c: AVPictureInPictureController) { state.willStop() }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        let paused = state.didStop()
        if UIApplication.shared.applicationState == .background {
            // closed from over another app: nobody can see the picture now, so it lets go of its camera like the rest
            Players.enlarged?()?.rest()
        } else if paused {
            onPlaying?(true)        // closed while paused: back in the app the picture runs again
        }
        settle()
        #if DEVTOOLS
        DevTest.say("pip: stopped")
        #endif
    }
    /// The window's button for going back to the app. The large view is still open behind it, so there is nothing to rebuild.
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        done(true)
    }

    // MARK: what the window asks about the picture

    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {
        #if DEVTOOLS
        DevTest.say("pip: set playing \(playing) (paused was \(state.paused))")
        #endif
        guard state.setPlaying(playing) else { return }
        onPlaying?(playing)
        c.invalidatePlaybackState()
    }
    /// A camera has no end: the window shows no bar to drag.
    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }
    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { state.paused }
    func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval interval: CMTime, completion done: @escaping () -> Void) { done() }
}

/// What happens to the pictures as the app leaves the front. Until now the system simply cut them all; with a floating
/// window the app runs on, so each picture nobody can see is let go here, and only the floating one stays connected.
enum Away {
    /// A locked phone cannot show a camera. Stop every stream, including one floating in Picture in Picture.
    /// The floating window is closed, not let go of: the large view is still there when the phone is unlocked, and
    /// must find its window, its automatic floating and its pause and play as it left them.
    /// (The system says a phone is locked only when it has a passcode; one without is not told apart from a dark screen.)
    static func locked() {
        PiP.current?.bringBack()
        for p in Players.wall.values { p.rest() }
        Players.enlarged?()?.rest()
    }

    /// Back in front: a camera that was floating over other apps goes back into its place in the app, where the
    /// window would only cover it.
    static func back() {
        guard let pip = PiP.current, pip.away else { return }
        pip.away = false
        pip.bringBack()
    }

    static func left() {
        PiP.current?.away = true
        for p in Players.wall.values { p.rest() }
        #if DEVTOOLS
        DevTest.say("away: \(Players.wall.count) wall pictures rest · large \(Players.enlarged?() == nil ? "none" : "\(PiP.current?.state.leaving(auto: PiP.current?.auto == true, live: Players.enlarged?()?.live == true) ?? .sleep)")")
        #endif
        guard let large = Players.enlarged?() else { return }
        let pip = PiP.current
        switch pip?.state.leaving(auto: pip?.auto == true, live: large.live) ?? .sleep {
        case .keep: break
        case .sleep: large.rest()
        case .wait:
            // the system floats it by itself in the moment after the app is left: if it has not by then, it lets go too
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak large] in
                guard UIApplication.shared.applicationState == .background, PiP.current?.state.settled != .keep else { return }
                large?.rest()
            }
        }
    }
}

/// The setting for floating by itself, for the app's Settings screen.
struct PiPSettings: View {
    @AppStorage("pipAuto") private var auto = false
    @AppStorage("lockOnOpen") private var lockOnOpen = false

    var body: some View {
        if PiP.supported {
            Section {
                // with Lock Camdwell on nothing floats by itself, so the switch would do nothing
                Toggle("Float the Camera When Leaving", isOn: $auto).disabled(lockOnOpen)
            } header: { Text("Picture in Picture") } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("A camera's large view has a button that floats it in a small window over other apps. With this on, it floats by itself when you leave Camdwell from a large view.")
                    Text("A floating camera stays connected and keeps using data until its window is closed.")
                    if lockOnOpen {
                        Text("Lock Camdwell is on, so a camera does not float by itself. Any floating camera stops when your phone locks.")
                    }
                }
            }
        }
    }
}
