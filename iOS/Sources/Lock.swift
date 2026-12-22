import SwiftUI
import LocalAuthentication

/// The optional lock: with it switched on in Settings, Camdwell asks for Face ID, Touch ID or the passcode each time
/// it is opened. Nothing about it leaves the device.
final class Gate: ObservableObject {
    static let shared = Gate()
    /// Starts locked when the lock is switched on; the first unlock is asked for as the app comes to the front.
    @Published var locked = UserDefaults.standard.bool(forKey: "lockOnOpen")
    /// Set when the lock had to be switched off because this device has no passcode to hold it: Settings says so.
    @Published var noPasscode = false
    private var asking = false

    /// Whether this device can ask for Face ID, Touch ID or a passcode at all.
    static var canAsk: Bool { var e: NSError?; return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &e) }

    func unlock() {
        guard locked, !asking else { return }
        let c = LAContext()
        var e: NSError?
        // a device with no passcode at all cannot be asked: the lock then has nothing to hold it and opens, and is
        // switched off in Settings too, which says why, so that it does not stay on while holding nothing
        guard c.canEvaluatePolicy(.deviceOwnerAuthentication, error: &e) else {
            locked = false; noPasscode = true
            UserDefaults.standard.set(false, forKey: "lockOnOpen")
            return
        }
        asking = true
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Camdwell to see your cameras.") { ok, _ in
            DispatchQueue.main.async { self.asking = false; if ok { self.locked = false } }
        }
    }
}

/// What covers the cameras while Camdwell is locked.
struct LockScreen: View {
    @ObservedObject private var gate = Gate.shared
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.tint).accessibilityHidden(true)
                Text("Camdwell is locked").font(.title2.weight(.semibold))
                Button { gate.unlock() } label: { Text("Unlock").frame(maxWidth: 220) }.buttonStyle(.borderedProminent).tint(Color.solidTint).controlSize(.large)
            }
            .foregroundStyle(.white).padding(24)
        }
        .onAppear { gate.unlock() }
    }
}

/// Black with the app's name, shown while the app is not in front, so that the app switcher shows no cameras.
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Text("Camdwell").font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
        }
    }
}

/// Covers what it is put on while Camdwell is locked, and (with the lock on) while the app is not in front. A sheet or
/// the large view is a layer of its own that the cover on the wall does not reach, so each one carries it.
struct LockCovered: ViewModifier {
    @ObservedObject private var gate = Gate.shared
    @AppStorage("lockOnOpen") private var lockOnOpen = false
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(lockOnOpen && gate.locked)
            .overlay { if lockOnOpen && gate.locked { LockScreen() } }
            // not the lock itself: the phase is also "inactive" while Face ID asks, and that must not lock again
            .overlay { if lockOnOpen && phase != .active { PrivacyCover() } }
    }
}

extension View {
    func lockCovered() -> some View { modifier(LockCovered()) }
}
