import SwiftUI
import WidgetKit
import Combine
import CamKit

/// Keeps the widgets supplied: the camera names, and for each camera that has a Home Screen widget a small picture
/// of what the app last saw of it. Nothing is kept of a camera without one (a Lock Screen widget shows no picture
/// and does not count), or while Lock Camdwell is on.
/// Used on the main thread; the files are written on a queue of their own.
final class WidgetFeed: @unchecked Sendable {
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
    private let files = DispatchQueue(label: "camdwell.widget-shelf", qos: .utility)
    #if DEVTOOLS
    /// Set by the tests: cameras treated as having a widget.
    var forced = Set<String>()
    #endif

    private var locks: Bool { UserDefaults.standard.bool(forKey: "lockOnOpen") }

    @MainActor func start(lib: Library) {
        guard self.lib == nil, WidgetStore.shelf != nil else { return }
        self.lib = lib
        lib.$cameras.dropFirst().debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }.store(in: &watching)
        Plus.shared.objectWillChange.debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }.store(in: &watching)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.sweep() }
        // a moment after the wall is up: which cameras are the free ones is settled by the wall on screen, not here
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                #if DEVTOOLS
                // `--dev-widget 0,2`: those cameras of the wall on screen are treated as having a widget
                for i in (DevTest.arg("--dev-widget") ?? "").split(separator: ",").compactMap({ Int($0) }) where lib.visible.indices.contains(i) {
                    self?.forced.insert(lib.visible[i].id.uuidString)
                }
                #endif
                self?.sync()
            }
        }
    }

    /// Brings the shared folder into step with the camera list and the lock, asks the system which cameras have a
    /// widget, removes the pictures of those that have none, and then takes whatever pictures are due.
    @MainActor func sync(thenSweep: Bool = true) {
        guard let lib, let shelf = WidgetStore.shelf else { return }
        let plus = Plus.shared.open
        let list = lib.cameras.map { WidgetShelf.Camera(id: $0.id.uuidString, name: $0.name, wall: lib.group(of: $0), open: plus || !lib.beyondFree($0, free: Plus.freeCameras)) }
        let locks = self.locks
        // the list and the lock are written at once, before the system is asked anything: Lock Camdwell switched on
        // removes every picture now, not when the system has answered
        files.async { [weak self] in
            guard shelf.set(cameras: list, locks: locks) else { return }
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
                self.files.async {
                    let dropped = shelf.drop(except: ids)
                    DispatchQueue.main.async {
                        #if DEVTOOLS
                        DevTest.say("widget: list \(list.count) cameras · locks=\(locks) · with a widget \(ids.count) · dropped=\(dropped)")
                        #endif
                        if dropped { self.reload() }
                        if thenSweep { self.sweep() }
                    }
                }
            }
        }
    }

    /// The app is leaving the front: the picture of each camera with a widget is taken now, so the widget on the
    /// Home Screen shows what was on screen a moment ago. Called before the pictures let go of their cameras.
    @MainActor func left() {
        let task = UIApplication.shared.beginBackgroundTask(withName: "widget pictures", expirationHandler: nil)
        sweep(leaving: true)
        sync(thenSweep: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { UIApplication.shared.endBackgroundTask(task) }
    }

    /// Takes a new picture of each camera that has a widget and is due one, from whichever of its pictures is live.
    /// Nothing waits in here: as the app leaves, the pictures must be asked for before they let go of their cameras.
    func sweep(leaving: Bool = false) {
        guard let lib, let shelf = WidgetStore.shelf, !wanted.isEmpty, !locks else { return }
        guard leaving || UIApplication.shared.applicationState == .active else { return }
        let now = Date()
        for cam in lib.cameras where wanted.contains(cam.id.uuidString) {
            // by this run's own record: after a restart every widget's camera is simply taken again
            guard WidgetShelf.due(taken: lastKept[cam.id.uuidString], now: now, every: leaving ? 15 : 300) else { continue }
            take(cam, at: now, shelf)
        }
    }

    private func take(_ cam: SavedCamera, at now: Date, _ shelf: WidgetShelf) {
        let id = cam.id.uuidString
        // the large view's picture when it is this camera's (it is the sharper one), else the wall tile's
        let large = Players.enlargedCamera == cam.id ? Players.enlarged?() : nil
        guard !busy.contains(id), let player = [large, Players.wall[cam.id]].compactMap({ $0 }).first(where: { $0.live }) else { return }
        busy.insert(id)
        player.snapshot { image in
            guard let image else { self.busy.remove(id); return }
            self.files.async {
                let jpeg = WidgetFeed.small(image)
                let kept = jpeg.map { shelf.keep($0, of: id, at: now) } ?? false
                DispatchQueue.main.async {
                    self.busy.remove(id)
                    if kept { self.lastKept[id] = now }
                    #if DEVTOOLS
                    DevTest.say("widget: \(kept ? "kept" : "did not keep") \(cam.name) \(Int(image.size.width))x\(Int(image.size.height)) as \(jpeg?.count ?? 0) bytes")
                    #endif
                    if kept { self.reload() }
                }
            }
        }
    }

    /// Asks the system to draw the widgets again, once for however many pictures were kept in the same moment.
    private func reload() {
        guard !reloading else { return }
        reloading = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.reloading = false
            // both kinds: the Lock Screen one shows the camera's name, which may be what changed
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// The picture made small for a widget, as a JPEG.
    static func small(_ image: UIImage) -> Data? {
        let px = (Int(image.size.width * image.scale), Int(image.size.height * image.scale))
        let fit = WidgetShelf.fit(width: px.0, height: px.1)
        guard fit.width > 0, fit.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        let size = CGSize(width: fit.width, height: fit.height)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.7)
    }
}
