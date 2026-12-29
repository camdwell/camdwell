import SwiftUI
import Combine
import CamKit

/// Camdwell Plus on the Mac: the same single purchase as on iPhone and iPad (`Plus`), told to the camera library,
/// which shows no picture of a camera past the free ones and records none.
@MainActor enum PlusGate {
    private static var watching: AnyCancellable?

    static func start(_ lib: Library, window: @escaping () -> Void) {
        Plus.shared.start()
        func tell() { if lib.plusOpen != Plus.shared.open { lib.plusOpen = Plus.shared.open; WidgetFeed.shared.sync() } }
        // (told before the change is made: looked at once it has been)
        watching = Plus.shared.objectWillChange.receive(on: DispatchQueue.main).sink { _ in
            tell()
            // a purchase begun on Camdwell's page in the App Store: the purchase window opens and carries it on
            if Plus.shared.asked, Plus.shared.screens == 0 { window(); WallCommands.shared.buying = true }
        }
        tell()
    }
}

/// What Camdwell Plus is, its price, and the buttons to buy or restore it.
struct PlusPanel: View {
    @ObservedObject private var plus = Plus.shared
    /// Closes the window it is shown in; nil in Settings.
    var close: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "rectangle.grid.3x2.fill").font(.system(size: 44)).foregroundStyle(.tint).padding(.top, 8).accessibilityHidden(true)
            Text("Camdwell Plus").font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text("Camdwell is free for up to \(Plus.freeCameras) cameras, with everything working on them. Camdwell Plus lifts that limit.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                Label("As many cameras and walls as you have", systemImage: "infinity")
                Label("Paid once. No subscription, no account", systemImage: "checkmark.seal")
                Label("One purchase for your Mac, iPhone and iPad", systemImage: "macbook.and.iphone")
                Label("Shared with your family through Family Sharing", systemImage: "person.2")
                Label("Your video stays on your own devices, unless you switch on Remote Access", systemImage: "lock")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
            if plus.unlocked {
                Label("Camdwell Plus is unlocked on this Apple account.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if let p = plus.product {
                Button { plus.buy() } label: { Text(plus.busy ? "Talking to the App Store…" : "Unlock for \(p.displayPrice)").frame(minWidth: 220) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(plus.busy)
            } else {
                Text("The App Store has not answered with the price yet. Check the connection and try again.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button(plus.loading ? "Asking the App Store…" : "Try Again") { plus.again() }.controlSize(.large).disabled(plus.loading)
            }
            HStack {
                Button("Restore an Earlier Purchase") { plus.restore() }.disabled(plus.busy)
                if let close { Button("Close") { close() }.keyboardShortcut(.cancelAction) }
            }
            if !plus.note.isEmpty { Text(plus.note).font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(24).frame(width: 460)
        .onAppear { plus.start(); plus.again(); plus.screens += 1 }
        .onDisappear { plus.screens -= 1 }
        // a purchase begun in the App Store goes on from here
        .task(id: plus.asked && !plus.busy) { plus.carryOn() }
    }
}
