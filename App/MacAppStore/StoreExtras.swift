import SwiftUI
import StoreKit
import CamKit

/// The menu's two items for the demonstration cameras.
struct DemoButtons: View {
    @ObservedObject var lib: Library
    let window: () -> Void
    var body: some View {
        Button("Show the Demonstration Cameras") { window(); lib.addDemo(); NotificationCenter.default.post(name: WallCommands.wallNote, object: nil) }
        Button("Remove the Demonstration Cameras") { lib.removeDemo() }.disabled(!lib.hasDemo)
    }
}

/// What General in Settings has besides, in the App Store's copy: the demonstration cameras, widgets, and what Camdwell talks to.
struct StoreGeneral: View {
    @ObservedObject var lib: Library
    private func words(_ s: String) -> some View { Text(s).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    var body: some View {
        Section {
            Button(lib.hasDemo ? "Remove the Demonstration Cameras" : "Add the Demonstration Cameras") {
                if lib.hasDemo { lib.removeDemo() } else { lib.addDemo(); NotificationCenter.default.post(name: WallCommands.wallNote, object: nil) }
            }
        } footer: { words("Six sample pictures that are part of the app, for trying Camdwell without a camera. They do not count towards the \(Plus.freeCameras) free cameras.") }
        Section("Widgets") {
            words("A widget on the desktop or in Notification Centre shows a camera's latest picture. To add one, right-click the desktop, choose Edit Widgets and pick Camdwell. The picture is from when Camdwell last showed that camera, not live.")
        }
        Section("About") {
            LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            Link("Help and Support", destination: URL(string: "https://camdwell.com/mac-help.html")!)
            Link("Privacy", destination: URL(string: "https://camdwell.com/privacy.html")!)
            words("Camdwell talks only to your cameras and recorders, to your own Camdwell server if you set one up, and to Cloudflare if you use it for Remote Access. No account.")
        }
    }
}

/// Asks for an App Store rating when ReviewAsk says it is the moment, after one of the person's own cameras was watched
/// large, as on iPhone. Demonstration cameras do not count.
struct RatingAsk {
    let ask: () -> Void
    let busy: () -> Bool

    func watched(_ cam: SavedCamera) {
        guard !Library.isDemo(cam) else { return }
        #if DEVTOOLS
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--dev") }) { return }
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let key = "reviewAsk"
            var r = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ReviewAsk.self, from: $0) } ?? ReviewAsk()
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let now = r.watched(day: ReviewAsk.day(Date()), version: version, hold: busy() || !NSApp.isActive)
            if let d = try? JSONEncoder().encode(r) { UserDefaults.standard.set(d, forKey: key) }
            if now { ask() }
        }
    }
}
