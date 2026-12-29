import SwiftUI
import WidgetKit
import Combine
import CamKit

/// Keeps the Mac's widgets supplied: the camera names, and for each camera that has a widget a small picture of what
/// Camdwell last saw of it. Nothing is kept of a camera without one. A camera that Camdwell is playing has its picture
/// kept again every few minutes for as long as Camdwell is open, whichever wall is in front.
/// Used on the main thread; the pictures are made and the files written on a queue of their own.
final class WidgetFeed {
    static let shared = WidgetFeed()

    private weak var lib: Library?
    /// The cameras that have a widget, as the system last said.
    private var wanted = Set<String>()
    /// Cameras whose picture is being taken now.
    private var busy = Set<String>()
    private var timer: Timer?
    private var watching = Set<AnyCancellable>()
    private var reloading = false
    /// When each camera's picture was last kept, in this run of the app.
    private var lastKept = [String: Date]()
    /// What each camera's last kept picture was, to tell a new picture from the same one handed over again.
    private var lastPicture = [String: Int]()
    private var sweeps = 0
    private let files = DispatchQueue(label: "camdwell.widget-shelf", qos: .utility)
    #if DEVTOOLS
    /// Set by the tests: cameras treated as having a widget.
    var forced = Set<String>()
    #endif

    func start(lib: Library) {
        // (no shelf: this copy of Camdwell was not signed for the folder it shares with its widget, and has none)
        guard self.lib == nil, WidgetStore.shelf != nil else { return }
        self.lib = lib
        lib.$cameras.dropFirst().debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.sync() }.store(in: &watching)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.tick() }
        // (coming back to Camdwell from the desktop, where a widget may just have been added or given its camera)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.sync() }.store(in: &watching)
        // a moment after the wall is up, so that there are pictures to take
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            #if DEVTOOLS
            if let name = DevTest.arg("--dev-widget"), let c = lib.cameras.first(where: { $0.name == name }) { self?.forced.insert(c.id.uuidString) }
            #endif
            self?.sync()
        }
    }

    /// Every half minute a picture that is due is taken; every minute the system is asked again which cameras have a
    /// widget, since one may have been added, given another camera or taken away on the desktop meanwhile.
    private func tick() {
        sweeps += 1
        if sweeps % 2 == 0 { sync() } else { sweep() }
    }

    /// Brings the shared folder into step with the camera list, asks the system which cameras have a widget, removes
    /// the pictures of those that have none, and then takes whatever pictures are due.
    func sync() {
        guard let lib, let shelf = WidgetStore.shelf else { return }
        let list = lib.cameras.map { WidgetShelf.Camera(id: $0.id.uuidString, name: $0.name, wall: lib.group(of: $0), open: !lib.locked($0)) }
        files.async { [weak self] in
            guard shelf.set(cameras: list, locks: false) else { return }
            DispatchQueue.main.async { self?.reload() }
        }
        WidgetCenter.shared.getCurrentConfigurations { [weak self] result in
            // the system could not say which cameras have a widget: nothing is removed on a guess
            guard let found = try? result.get() else { return }
            var ids = Set(found.filter { $0.kind == WidgetShelf.kind }
                .compactMap { $0.widgetConfigurationIntent(of: CameraWidgetIntent.self)?.camera?.id })
            DispatchQueue.main.async {
                guard let self else { return }
                #if DEVTOOLS
                ids.formUnion(self.forced)
                #endif
                self.wanted = ids
                // a camera whose widget went has its picture removed below; should the widget come back, it is taken anew
                self.lastKept = self.lastKept.filter { ids.contains($0.key) }
                self.lastPicture = self.lastPicture.filter { ids.contains($0.key) }
                self.files.async {
                    let dropped = shelf.drop(except: ids)
                    DispatchQueue.main.async {
                        #if DEVTOOLS
                        print("dev: widget list \(list.count) cameras · with a widget \(ids.count) · dropped=\(dropped)"); fflush(stdout)
                        #endif
                        if dropped { self.reload() }
                        self.sweep()
                    }
                }
            }
        }
    }

    /// Takes a new picture of each camera that has a widget and is due one, from its wall picture if that is playing.
    private func sweep() {
        guard let lib, let shelf = WidgetStore.shelf, !wanted.isEmpty else { return }
        let now = Date()
        for cam in lib.cameras where wanted.contains(cam.id.uuidString) {
            // by this run's own record: after a restart every widget's camera is simply taken again
            guard WidgetShelf.due(taken: lastKept[cam.id.uuidString], now: now) else { continue }
            take(cam, at: now, shelf)
        }
    }

    private func take(_ cam: SavedCamera, at now: Date, _ shelf: WidgetShelf) {
        let id = cam.id.uuidString
        // (looked up, never made: a view-only camera plays only while its wall is shown, and is not connected for a widget)
        guard !busy.contains(id), let player = Players.wall[cam.id], player.live else { return }
        busy.insert(id)
        let before = lastPicture[id]
        files.async {
            // the camera's newest complete picture, made small. Where no new one could be made, the last one comes
            // back: that is not kept again, or an old picture would carry the present time.
            let jpeg = Snapshotter.shared.jpeg(cam.id, player, width: 800)
            let mark = jpeg?.hashValue
            let kept = jpeg.map { mark != before && shelf.keep($0, of: id, at: now) } ?? false
            DispatchQueue.main.async {
                self.busy.remove(id)
                if kept { self.lastKept[id] = now; self.lastPicture[id] = mark }
                #if DEVTOOLS
                print("dev: widget \(kept ? "kept" : "did not keep") \(cam.name) as \(jpeg?.count ?? 0) bytes"); fflush(stdout)
                #endif
                if kept { self.reload() }
            }
        }
    }

    /// Asks the system to draw the widgets again, once for however many pictures were kept in the same moment.
    private func reload() {
        guard !reloading else { return }
        reloading = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.reloading = false
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
