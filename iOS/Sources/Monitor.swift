import SwiftUI
import UIKit.UIGestureRecognizerSubclass
import CamKit

/// Monitor mode: a device left showing a wall, such as a spare iPad on a charger. With it switched on in Settings the
/// wall's buttons go away until the screen is touched, the walls can take turns, the screen stays on, and it can be
/// turned down at night. The rules are `MonitorMode` and `Dimmer` in CamKit; this does what they say.
@MainActor final class Monitor: ObservableObject {
    static let shared = Monitor()
    /// The wall's buttons are out of sight now.
    @Published private(set) var hidden = false
    /// The first time the buttons go: a line says how to bring them back.
    @Published private(set) var hint = false
    /// Something is open over the wall (a panel, a camera shown large, a question): the wall is left as it is.
    var rootBusy = false
    var wallBusy = false

    private var touched = CACurrentMediaTime()
    private var shown = CACurrentMediaTime()
    private var dimmer = Dimmer()
    private var timer: Timer?
    private weak var lib: Library?
    private var watchers = [ObjectIdentifier: TouchWatcher]()

    nonisolated static var on: Bool { UserDefaults.standard.bool(forKey: "monitorMode") }
    /// A whole number from the settings, or `otherwise` when it was never set.
    nonisolated private static func number(_ key: String, _ otherwise: Int) -> Int {
        let d = UserDefaults.standard
        return d.object(forKey: key) == nil ? otherwise : d.integer(forKey: key)
    }
    nonisolated static let nightFrom = 22 * 60, nightTo = 6 * 60, nightLevel = 0.1

    /// Called once the wall is there. Looks every second at what monitor mode should be doing.
    func start(lib: Library) {
        self.lib = lib
        guard timer == nil else { return }
        putBackAfterAnUncleanEnd()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let nc = NotificationCenter.default
        // leaving the front: the screen gets the person's own brightness back at once, and the buttons return
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.rest() } }
        // coming back: the wall that is showing starts its turn afresh
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.shown = CACurrentMediaTime(); self?.look() } }
        look()
    }

    /// The touch now on the screen is the one that brought the buttons back. It does that and nothing else: the wall
    /// moves as the buttons return, so what the finger came down on is not what it was aimed at.
    private(set) var waking = false

    /// A finger came down, anywhere in the app.
    func touchBegan() {
        if hidden { waking = true }
        touch()
    }

    /// A finger was lifted. The touch that brought the buttons back stays spent until everything it set off has run.
    func touchEnded() {
        touch()
        if waking { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.waking = false } }
    }

    /// Someone is using the screen.
    func touch() {
        touched = CACurrentMediaTime()
        if hidden { withAnimation(.easeInOut(duration: 0.2)) { hidden = false } }
        if hint { hint = false }
        dim(false)          // someone is here: their own brightness, so that they can see what they do
    }

    /// The wall on screen changed, by a turn or by the person's own choice: its turn starts now.
    func wallChanged() { shown = CACurrentMediaTime() }

    /// Monitor mode was switched on or off, or one of its choices changed.
    func settingsChanged() { shown = CACurrentMediaTime(); look() }

    private func rest() {
        dim(false)
        if hidden { hidden = false }
    }

    private func look() {
        guard let lib else { return }
        // touches are only watched once monitor mode has been switched on: nothing is added for anyone who never uses it
        if Monitor.on { watchTouches() }
        let front = UIApplication.shared.applicationState == .active
        let on = Monitor.on && front && !lib.cameras.isEmpty && !Gate.shared.locked
        let busy = rootBusy || wallBusy
        let now = CACurrentMediaTime()

        // The buttons. Someone who works the screen through VoiceOver or a switch needs them to stay where they are.
        let assisted = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
        let hide = on && !busy && !assisted && MonitorMode.hidden(now: now, touched: touched)
        if hide != hidden {
            withAnimation(.easeInOut(duration: 0.3)) { hidden = hide }
            if hide, !UserDefaults.standard.bool(forKey: "monitorHinted") {
                UserDefaults.standard.set(true, forKey: "monitorHinted")
                withAnimation { hint = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { withAnimation { self.hint = false } }
            }
        }

        // The walls take turns. A wall of nothing but locked tiles (past the free cameras) is passed over.
        if on, !busy, MonitorMode.due(now: now, shown: shown, touched: touched, every: Monitor.number("monitorTurn", 0)) {
            let open = Plus.shared.open
            let walls = lib.walls.filter { w in open || lib.cameras.contains { lib.group(of: $0) == w && !lib.beyondFree($0, free: Plus.freeCameras) } }
            shown = now
            if let next = MonitorMode.next(after: lib.wall, in: walls), next != lib.wall {
                lib.show(wall: next)
                #if DEVTOOLS
                DevTest.say("monitor: wall \(next)")
                #endif
            }
        }

        // The night.
        let d = UserDefaults.standard
        dim(on && d.bool(forKey: "monitorDim") && MonitorMode.dimNow(minute: MonitorMode.minute(Date()), from: Monitor.number("monitorDimFrom", Monitor.nightFrom),
                                                                     to: Monitor.number("monitorDimTo", Monitor.nightTo), now: now, touched: touched))
    }

    // MARK: the screen's brightness

    private var screen: UIScreen? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first }

    private func dim(_ want: Bool) {
        guard want || dimmer.own != nil, let s = screen else { return }
        let d = UserDefaults.standard
        let level = d.object(forKey: "monitorDimLevel") == nil ? Monitor.nightLevel : d.double(forKey: "monitorDimLevel")
        guard let to = dimmer.step(dim: want, level: level, screen: Double(s.brightness)) else {
            if dimmer.own == nil { d.removeObject(forKey: "monitorOwnBrightness") }
            return
        }
        s.brightness = CGFloat(to)
        // what to put back is also written down, in case the app is ended while the screen is turned down
        if let own = dimmer.own { d.set([own, to], forKey: "monitorOwnBrightness") } else { d.removeObject(forKey: "monitorOwnBrightness") }
        #if DEVTOOLS
        DevTest.say(String(format: "monitor: brightness %.2f", to))
        #endif
    }

    /// If the app was ended while it had the screen turned down (it could not put the brightness back), and the screen
    /// is still as it was left, the person's own brightness is put back now.
    private func putBackAfterAnUncleanEnd() {
        let d = UserDefaults.standard
        guard let pair = d.array(forKey: "monitorOwnBrightness") as? [Double], pair.count == 2 else { return }
        d.removeObject(forKey: "monitorOwnBrightness")
        if let s = screen, abs(Double(s.brightness) - pair[1]) < 0.02, pair[0] > pair[1] { s.brightness = CGFloat(pair[0]) }
    }

    // MARK: touches

    /// Every window is given something that notices a touch and takes nothing from it, so that a touch anywhere (the
    /// wall, a panel, a camera shown large) counts as someone being there.
    private func watchTouches() {
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows where watchers[ObjectIdentifier(w)] == nil {
                let g = TouchWatcher { [weak self] phase in
                    switch phase {
                    case .began: self?.touchBegan()
                    case .moved: self?.touch()
                    case .ended: self?.touchEnded()
                    }
                }
                w.addGestureRecognizer(g)
                watchers[ObjectIdentifier(w)] = g
            }
        }
        watchers = watchers.filter { $0.value.view != nil }
    }
}

/// Notices touches and never takes them: every other gesture goes on as if this were not there.
final class TouchWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    enum Phase { case began, moved, ended }
    private let seen: (Phase) -> Void
    init(_ seen: @escaping (Phase) -> Void) {
        self.seen = seen
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { seen(.began) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { seen(.moved) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { seen(.ended); state = .failed }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { seen(.ended); state = .failed }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Monitor mode's part of Settings.
struct MonitorSettings: View {
    @EnvironmentObject var lib: Library
    @AppStorage("monitorMode") private var on = false
    @AppStorage("monitorTurn") private var turn = 0
    @AppStorage("monitorDim") private var dim = false
    @AppStorage("monitorDimFrom") private var from = Monitor.nightFrom
    @AppStorage("monitorDimTo") private var to = Monitor.nightTo
    @AppStorage("monitorDimLevel") private var level = Monitor.nightLevel

    var body: some View {
        Section {
            Toggle("Monitor Mode", isOn: $on)
            if on {
                Picker("Show the Next Wall", selection: $turn) {
                    ForEach(MonitorMode.turns, id: \.self) { s in Text(MonitorSettings.every(s)).tag(s) }
                }
                Toggle("Dim at Night", isOn: $dim)
                if dim {
                    DatePicker("Dim From", selection: time($from), displayedComponents: .hourAndMinute)
                    DatePicker("Dim Until", selection: time($to), displayedComponents: .hourAndMinute)
                    Picker("Brightness at Night", selection: $level) {
                        Text("Lowest").tag(0.0)
                        Text("Low").tag(0.1)
                        Text("Medium").tag(0.3)
                    }
                }
            }
        } header: { Text("Monitor mode") } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("For a device left showing your cameras, such as a spare iPad on a charger. After a few seconds without a touch, the wall's buttons go away until you touch the screen. The screen stays on while Camdwell is in front.")
                if on {
                    if turn > 0, lib.walls.count < 2 { Text("There is one wall, so it stays. Walls take turns once there are two or more.") }
                    if turn > 0, lib.walls.count > 1 { Text("A wall stays for at least 30 seconds after the screen is touched.") }
                    Text("With VoiceOver or Switch Control on, the buttons stay where they are.")
                    if dim { Text("At night the screen is turned down, never up. A touch brings your own brightness back for a minute. In the morning it returns by itself.") }
                    Text("To keep this device on Camdwell alone, switch on Guided Access in the Settings app, under Accessibility.")
                }
            }
        }
        .onChange(of: on) { _, _ in Monitor.shared.settingsChanged() }
        .onChange(of: turn) { _, _ in Monitor.shared.settingsChanged() }
        .onChange(of: dim) { _, _ in Monitor.shared.settingsChanged() }
    }

    static func every(_ seconds: Int) -> String {
        switch seconds {
        case 0: return "Never"
        case ..<60: return "Every \(seconds) Seconds"
        case 60: return "Every Minute"
        default: return "Every \(seconds / 60) Minutes"
        }
    }

    /// A time of day kept as minutes after midnight, shown as a time to pick.
    private func time(_ m: Binding<Int>) -> Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: m.wrappedValue / 60, minute: m.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
                set: { m.wrappedValue = MonitorMode.minute($0) })
    }
}
