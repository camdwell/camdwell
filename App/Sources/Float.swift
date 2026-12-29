import SwiftUI
import CamKit

/// A camera in a small window that stays over every other window, as picture in picture does on the iPhone. One
/// camera floats at a time. It plays the camera's lighter stream through a player of its own, so the wall and the
/// recording go on as they were, and it keeps playing while Camdwell's main window is closed or behind other apps.
final class FloatWindow: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = FloatWindow()
    /// The camera that is floating; nil when none is.
    @Published private(set) var camera: UUID?
    private var panel: NSPanel?
    private var player: LivePlayer?

    /// Floats this camera, or takes it down if it is the one floating.
    func toggle(_ cam: SavedCamera, lib: Library) {
        if camera == cam.id { close() } else { show(cam, lib: lib) }
    }

    func show(_ cam: SavedCamera, lib: Library) {
        player?.stop()
        let p = LivePlayer()
        player = p
        if let (url, c) = lib.stream(cam, main: false) { p.play(url, c, askKey: lib.keyAsk(cam, main: false)) }
        else { p.status = "This camera's login is not saved on this Mac. Remove it and add it again." }
        if panel == nil {
            // a panel that does not take the keyboard: clicking it leaves whatever app is in front where it is
            let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 225), styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            w.isFloatingPanel = true
            w.level = .floating
            w.hidesOnDeactivate = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.isReleasedWhenClosed = false
            w.contentAspectRatio = NSSize(width: 16, height: 9)
            w.contentMinSize = NSSize(width: 240, height: 135)
            w.backgroundColor = .black
            w.delegate = self
            if w.setFrameUsingName("CamdwellFloat") {
                w.setContentSize(NSSize(width: w.contentLayoutRect.width, height: (w.contentLayoutRect.width * 9 / 16).rounded()))      // the shape it is held to
            } else if let s = NSScreen.main?.visibleFrame {
                w.setFrameOrigin(NSPoint(x: s.maxX - w.frame.width - 24, y: s.minY + 24))       // bottom right, clear of the Dock
            }
            w.setFrameAutosaveName("CamdwellFloat")
            panel = w
        }
        panel?.contentView = NSHostingView(rootView: FloatView(cam: cam, player: p))
        panel?.title = cam.name
        camera = cam.id
        panel?.orderFrontRegardless()
        #if DEVTOOLS
        print("dev: float show \(cam.name)"); fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak p] in
            guard let self, let p, self.player === p, let w = self.panel else { return }
            print("dev: float live=\(p.live) drawn=\(p.drawn) level=\(w.level == .floating) visible=\(w.isVisible) size=\(Int(w.frame.width))x\(Int(w.frame.height)) title=\(w.title)"); fflush(stdout)
        }
        #endif
    }

    func close() { panel?.close() }

    /// The camera was removed from Camdwell, or is no longer this Mac's to show.
    func closeIfShowing(_ id: UUID) { if camera == id { close() } }

    /// Looked at every second: a floating camera that is no longer in Camdwell (its server or recorder was removed,
    /// or the server no longer has it) is taken down.
    func check(_ lib: Library) { if let id = camera, !lib.cameras.contains(where: { $0.id == id && !lib.locked($0) }) { close() } }

    func windowWillClose(_ n: Notification) {
        player?.stop()
        player = nil
        camera = nil
        panel?.contentView = NSView()
        #if DEVTOOLS
        print("dev: float closed"); fflush(stdout)
        #endif
    }
}

struct FloatView: View {
    let cam: SavedCamera
    @ObservedObject var player: LivePlayer

    var body: some View {
        ZStack {
            Color.black
            StreamView(player: player)
            if !player.live {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(.white.opacity(0.7))
                    Text(player.status).font(.caption).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center).padding(.horizontal, 12)
                }
            }
        }
        .frame(minWidth: 240, minHeight: 135)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(cam.name), floating")
    }
}
