import SwiftUI
import LocalAuthentication

/// The optional lock: with it switched on in Settings, Camdwell asks for Face ID, Touch ID or the passcode each time
/// it is opened. Nothing about it leaves the device.
final class Gate: ObservableObject {
    static let shared = Gate()
    /// Starts locked when the lock is switched on; the first unlock is asked for as the app comes to the front.
    @Published var locked = UserDefaults.standard.bool(forKey: "lockOnOpen")
    private var asking = false

    func unlock() {
        guard locked, !asking else { return }
        let c = LAContext()
        var e: NSError?
        // a device with no passcode at all cannot be asked: the lock then has nothing to hold it and opens
        guard c.canEvaluatePolicy(.deviceOwnerAuthentication, error: &e) else { locked = false; return }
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
                Button { gate.unlock() } label: { Text("Unlock").frame(maxWidth: 220) }.buttonStyle(.borderedProminent).controlSize(.large)
            }
            .foregroundStyle(.white).padding(24)
        }
        .onAppear { gate.unlock() }
    }
}
