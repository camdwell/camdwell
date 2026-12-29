import SwiftUI
import CamKit

/// Monitor mode: a Mac left showing a wall, such as a Mac mini behind a screen on the wall. With it switched on in
/// Settings the wall's buttons go away until the pointer moves over the window or a key is pressed, the walls can take
/// turns, the screen is kept on, and the wall can be darkened at night. The rules are `MonitorMode` in CamKit, the
/// same as on the iPhone and the server's web page; this does what they say.
final class Monitor: ObservableObject {
    static let shared = Monitor()
    /// The wall's buttons are out of sight now.
    @Published private(set) var hidden = false
    /// How dark the wall is made now: 0 not at all, 1 black.
    @Published private(set) var dark = 0.0
    /// Something is open over the wall (a camera shown large, a sheet, a question, the recording being looked back
    /// through): the wall is left as it is.
    var busy = false

    private var touched = CACurrentMediaTime()
    private var shown = CACurrentMediaTime()
    private var timer: Timer?
    private weak var lib: Library?
    private weak var window: NSWindow?
    private var pointer = NSPoint.zero
    private var wall = ""
    private var watching: Any?
    private var awake: NSObjectProtocol?
    /// The toolbar was there when the buttons went: it is put back with them. (Someone who hid it themselves keeps it hidden.)
    private var hadToolbar = false

    static var on: Bool { UserDefaults.standard.bool(forKey: "monitorMode") }
    /// A whole number from the settings, or `otherwise` when it was never set.
    private static func number(_ key: String, _ otherwise: Int) -> Int {
        let d = UserDefaults.standard
        return d.object(forKey: key) == nil ? otherwise : d.integer(forKey: key)
    }
    static let nightFrom = 22 * 60, nightTo = 6 * 60, nightDark = 0.7

    /// Called once the window is there. Looks every second at what monitor mode should be doing.
    func start(lib: Library, window: NSWindow) {
        self.lib = lib
        self.window = window
        wall = lib.wall
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        look()
    }

    /// Someone is using the Mac: the pointer moved over the window, a button or a key was pressed.
    func touch() {
        touched = CACurrentMediaTime()
        if hidden { set(hidden: false) }
        if dark > 0 { withAnimation(.easeInOut(duration: 0.3)) { dark = 0 } }
    }

    /// Camdwell is quitting: the buttons and the toolbar are put back first, so that it does not start without them.
    func rest() { if hidden { set(hidden: false) } }

    /// Monitor mode was switched on or off, or one of its choices changed.
    func settingsChanged() { shown = CACurrentMediaTime(); look() }

    private func look() {
        guard let lib, let window else { return }
        FloatWindow.shared.check(lib)
        // presses and keys are only watched once monitor mode has been switched on: nothing is added for anyone who never uses it
        if Monitor.on, watching == nil {
            watching = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { [weak self] e in
                self?.touch()
                return e
            }
        }
        // if Camdwell was ended while it had the toolbar out of sight, the toolbar is put back
        if !hidden, let bar = window.toolbar, UserDefaults.standard.bool(forKey: "monitorHidToolbar") {
            UserDefaults.standard.removeObject(forKey: "monitorHidToolbar")
            if !bar.isVisible { bar.isVisible = true }
        }
        let now = CACurrentMediaTime()
        // the pointer moving over Camdwell's window is someone being there; moving elsewhere on the screen is not
        let p = NSEvent.mouseLocation
        if p != pointer {
            pointer = p
            if window.isVisible, window.frame.contains(p) { touch() }
        }
        // a wall chosen by the person starts its turn afresh
        if lib.wall != wall { wall = lib.wall; shown = now }

        let seen = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        let on = Monitor.on && seen && !lib.cameras.isEmpty && WallCommands.shared.shown

        // The buttons. Someone who works the Mac through VoiceOver or a switch needs them to stay where they are.
        let assisted = NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
        let hide = on && !busy && !assisted && MonitorMode.hidden(now: now, touched: touched)
        if hide != hidden { set(hidden: hide) }

        // The walls take turns.
        if on, !busy, MonitorMode.due(now: now, shown: shown, touched: touched, every: Monitor.number("monitorTurn", 0)) {
            shown = now
            // (a wall of nothing but locked tiles, past the free cameras, is passed over)
            let walls = lib.plusOpen ? lib.walls : lib.walls.filter { w in lib.cameras.contains { lib.group(of: $0) == w && !lib.locked($0) } }
            if let next = MonitorMode.next(after: lib.wall, in: walls), next != lib.wall {
                lib.show(wall: next)
                wall = next
                #if DEVTOOLS
                print("dev: monitor wall \(next)"); fflush(stdout)
                #endif
            }
        }

        // The night. A Mac's screen cannot be turned down by an app, so the wall itself is darkened.
        let d = UserDefaults.standard
        let night = on && d.bool(forKey: "monitorDim")
            && MonitorMode.dimNow(minute: MonitorMode.minute(Date()), from: Monitor.number("monitorDimFrom", Monitor.nightFrom),
                                  to: Monitor.number("monitorDimTo", Monitor.nightTo), now: now, touched: touched)
        let want = night ? min(max(d.object(forKey: "monitorDark") == nil ? Monitor.nightDark : d.double(forKey: "monitorDark"), 0), 0.9) : 0
        if want != dark {
            withAnimation(.easeInOut(duration: 1.5)) { dark = want }
            #if DEVTOOLS
            print(String(format: "dev: monitor dark %.2f", want)); fflush(stdout)
            #endif
        }

        // The screen stays on while the wall is in view.
        if on, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled], reason: "Showing cameras in monitor mode") }
        if !on, let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        #if DEVTOOLS
        if (awake != nil) != saidAwake { saidAwake = awake != nil; print("dev: monitor screen kept on=\(saidAwake)"); fflush(stdout) }
        #endif
    }
    #if DEVTOOLS
    private var saidAwake = false
    #endif

    private func set(hidden h: Bool) {
        withAnimation(.easeInOut(duration: 0.3)) { hidden = h }
        if let bar = window?.toolbar {
            if h { hadToolbar = bar.isVisible; if hadToolbar { bar.isVisible = false; UserDefaults.standard.set(true, forKey: "monitorHidToolbar") } }
            else if hadToolbar { bar.isVisible = true; hadToolbar = false; UserDefaults.standard.removeObject(forKey: "monitorHidToolbar") }
        }
        // the pointer goes with the buttons, and comes back the moment it is moved
        if h, let w = window, w.frame.contains(NSEvent.mouseLocation) { NSCursor.setHiddenUntilMouseMoves(true) }
        #if DEVTOOLS
        print("dev: monitor hidden=\(h) toolbar=\(window?.toolbar?.isVisible == true)"); fflush(stdout)
        #endif
    }
}

/// Monitor mode's tab in Settings.
struct MonitorSettings: View {
    @ObservedObject var lib: Library
    @AppStorage("monitorMode") private var on = false
    @AppStorage("monitorTurn") private var turn = 0
    @AppStorage("monitorDim") private var dim = false
    @AppStorage("monitorDimFrom") private var from = Monitor.nightFrom
    @AppStorage("monitorDimTo") private var to = Monitor.nightTo
    @AppStorage("monitorDark") private var dark = Monitor.nightDark

    var body: some View {
        Form {
            Section {
                Toggle("Monitor mode", isOn: $on)
                if on {
                    Picker("Show the next wall", selection: $turn) {
                        ForEach(MonitorMode.turns, id: \.self) { s in Text(MonitorSettings.every(s)).tag(s) }
                    }
                    Toggle("Dim at night", isOn: $dim)
                    if dim {
                        DatePicker("Dim from", selection: time($from), displayedComponents: .hourAndMinute)
                        DatePicker("Dim until", selection: time($to), displayedComponents: .hourAndMinute)
                        Picker("Brightness at night", selection: $dark) {
                            Text("Lowest").tag(0.85)
                            Text("Low").tag(0.7)
                            Text("Medium").tag(0.5)
                        }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("For a Mac left showing your cameras, such as a Mac mini behind a screen on the wall. After a few seconds without the pointer moving over Camdwell's window, the wall's buttons go away until you move the pointer there or press a key. The screen stays on while the wall is in view.")
                    if on {
                        if turn > 0, lib.walls.count < 2 { Text("There is one wall, so it stays. Walls take turns once there are two or more.") }
                        if turn > 0, lib.walls.count > 1 { Text("A wall stays for at least 30 seconds after the pointer is moved or a key is pressed.") }
                        Text("With VoiceOver or Switch Control on, the buttons stay where they are.")
                        if dim { Text("At night Camdwell darkens its own window, because an app cannot turn the Mac's screen down. Moving the pointer brings the picture back for a minute.") }
                        Text("For a screen that shows nothing but cameras, choose Enter Full Screen in the View menu.")
                    }
                }
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onChange(of: on) { _, _ in Monitor.shared.settingsChanged() }
        .onChange(of: turn) { _, _ in Monitor.shared.settingsChanged() }
        .onChange(of: dim) { _, _ in Monitor.shared.settingsChanged() }
    }

    static func every(_ seconds: Int) -> String {
        switch seconds {
        case 0: return "Never"
        case ..<60: return "Every \(seconds) seconds"
        case 60: return "Every minute"
        default: return "Every \(seconds / 60) minutes"
        }
    }

    /// A time of day kept as minutes after midnight, shown as a time to pick.
    private func time(_ m: Binding<Int>) -> Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: m.wrappedValue / 60, minute: m.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
                set: { m.wrappedValue = MonitorMode.minute($0) })
    }
}
