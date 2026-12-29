import SwiftUI
import StoreKit

/// Camdwell Plus: one purchase, made once, that lifts the limit of four cameras. Bought and restored through the
/// App Store; nothing about it is kept anywhere else.
@MainActor final class Plus: ObservableObject {
    static let shared = Plus()
    static let productID = "com.stephentemkin.camdwell.plus"
    static let freeCameras = 4

    /// True once the App Store confirms the purchase on this Apple account.
    /// Starts as it was last known, so someone who has bought it never sees locks while the App Store is being asked.
    @Published private(set) var unlocked = UserDefaults.standard.bool(forKey: "plusOwned")
    /// What the App Store offers; nil until it has answered (or when the purchase is not on sale yet).
    @Published private(set) var product: Product?
    @Published var note = ""
    /// A purchase was begun on Camdwell's page in the App Store: the purchase screen is to open and carry it on.
    @Published var asked = false
    /// How many purchase screens are up: one that is open carries such a purchase on itself.
    var screens = 0
    @Published private(set) var busy = false
    /// True while the price is being asked for again.
    @Published private(set) var loading = false
    /// False until the App Store has answered once about what this Apple account owns: until then no tile is locked
    /// (a buyer must not see locks for a moment), though the purchase screen still says what is known.
    @Published private(set) var known = false
    /// The limit applies only on a device where the purchase has actually been offered: a copy of the app that the
    /// App Store has never shown the product to (a test build before the product exists) is not held to it.
    @AppStorage("plusOffered") private var offered = false
    private var updates: Task<Void, Never>?
    private var intents: Task<Void, Never>?

    #if DEVTOOLS
    /// Set by the tests: "locked", "unlocked", or nil for the real state.
    nonisolated(unsafe) static var pretend: String?
    #endif

    /// Whether cameras beyond the free four are shown.
    var open: Bool {
        #if DEVTOOLS
        if let p = Plus.pretend { return p == "unlocked" }
        #endif
        return unlocked || !offered || !known
    }

    func start() {
        guard updates == nil else { return }
        updates = Task { for await t in Transaction.updates { if case .verified(let v) = t { await v.finish() }; await self.refresh() } }
        Task { await self.refresh(); await self.load() }       // what is owned first: asking for the price can wait on the network
        // a purchase begun on Camdwell's page in the App Store (where Camdwell Plus can be shown by itself) opens the app.
        // It is carried on by the purchase screen, so that how it went is seen, also by someone who has Plus already.
        intents = Task {
            for await intent in PurchaseIntent.intents where intent.product.id == Plus.productID {
                self.product = intent.product; self.offered = true
                await self.refresh()
                self.asked = true
            }
        }
    }

    /// The purchase screen is up: what was begun in the App Store goes on from here.
    func carryOn() {
        guard asked, !busy else { return }       // (while a restore runs it waits, and is called again after it)
        asked = false
        if !unlocked { buy() }
    }

    private func load() async {
        if let p = try? await Product.products(for: [Plus.productID]).first { product = p; offered = true }
    }

    private func refresh() async {
        var has = false
        for await e in Transaction.currentEntitlements {
            if case .verified(let t) = e, t.productID == Plus.productID, t.revocationDate == nil { has = true }
        }
        #if os(macOS)
        // A Mac records unattended: an App Store that lists nothing for a while (signed out, no answer) must not stop
        // cameras that were paid for. Only Apple taking the purchase back locks them at once; otherwise after 14 days.
        let d = UserDefaults.standard
        if has { d.removeObject(forKey: "plusMissing") }
        else if d.bool(forKey: "plusOwned") {
            var back = false
            if case .verified(let t)? = await Transaction.latest(for: Plus.productID), t.revocationDate != nil { back = true }
            let since = d.object(forKey: "plusMissing") as? Date ?? Date()
            d.set(since, forKey: "plusMissing")
            has = !back && Date().timeIntervalSince(since) < 14 * 86400
        }
        #endif
        if unlocked != has { unlocked = has }
        UserDefaults.standard.set(has, forKey: "plusOwned")
        // the purchase that was waiting for approval has come through
        if has, note.hasPrefix("The purchase is waiting") { note = "" }
        if !known { known = true }
    }

    /// Asks the App Store again for the price when it has not answered yet (the purchase screen was opened again).
    func again() {
        guard updates != nil, product == nil, !loading else { return }
        loading = true
        Task { await self.load(); await self.refresh(); loading = false }
    }

    func buy() {
        guard let product, !busy else { return }
        busy = true; note = ""
        Task {
            defer { busy = false }
            do {
                switch try await product.purchase() {
                case .success(let v):
                    if case .verified(let t) = v { await t.finish(); await refresh(); note = unlocked ? "Thank you. Every camera is unlocked." : ""; 
                        #if os(iOS)
                        if unlocked { Haptic.success() }
                        #endif
                    }
                    else { note = "The App Store could not confirm the purchase." }
                case .pending: note = "The purchase is waiting for approval. The cameras unlock when it goes through."
                case .userCancelled: break
                @unknown default: break
                }
            } catch StoreKitError.userCancelled {
            } catch let e as SKError where e.code == .paymentCancelled {
            } catch { note = "The purchase did not go through: \(error.localizedDescription)" }
        }
    }

    func restore() {
        guard !busy else { return }
        busy = true; note = ""
        Task {
            defer { busy = false }
            do { try await AppStore.sync(); await refresh(); note = unlocked ? "Restored. Every camera is unlocked." : "No earlier purchase was found on this Apple account." }
            catch StoreKitError.userCancelled { note = "Nothing was restored." }   // closing the sign-in is not an error
            catch let e as SKError where e.code == .paymentCancelled { note = "Nothing was restored." }
            catch { note = "The App Store could not be reached: \(error.localizedDescription)" }
        }
    }
}

#if os(iOS)
/// What Camdwell Plus is, its price, and the buttons to buy or restore it.
struct PlusScreen: View {
    @ObservedObject private var plus = Plus.shared
    @ObservedObject private var gate = Gate.shared
    @AppStorage("lockOnOpen") private var lockOnOpen = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "rectangle.grid.3x2.fill").font(.system(size: 46)).foregroundStyle(.tint).padding(.top, 24)
                    Text("Camdwell Plus").font(.title.weight(.semibold))
                    Text("Camdwell is free for up to \(Plus.freeCameras) cameras, with everything working on them. Camdwell Plus lifts that limit.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 12) {
                        Label("As many cameras and walls as you have", systemImage: "infinity")
                        Label("Paid once. No subscription, no account", systemImage: "checkmark.seal")
                        Label("Shared with your family through Family Sharing", systemImage: "person.2")
                        Label("Your video still goes nowhere but your own devices", systemImage: "lock")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
                    if plus.unlocked {
                        Label("Camdwell Plus is unlocked on this Apple account.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if let p = plus.product {
                        Button { plus.buy() } label: { HStack { Text(plus.busy ? "Talking to the App Store…" : "Unlock for \(p.displayPrice)"); if plus.busy { ProgressView() } }.frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).tint(Color.solidTint).controlSize(.large).disabled(plus.busy)
                    } else {
                        Text("The App Store has not answered with the price yet. Check the connection and try again.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button { plus.again() } label: { HStack { Text(plus.loading ? "Asking the App Store…" : "Try Again"); if plus.loading { ProgressView() } }.frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered).controlSize(.large).disabled(plus.loading)
                    }
                    Button("Restore an Earlier Purchase") { plus.restore() }.disabled(plus.busy)
                    if !plus.note.isEmpty { Text(plus.note).font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 22).frame(maxWidth: 520)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .onAppear { plus.start(); plus.again(); plus.screens += 1 }
        .onDisappear { plus.screens -= 1 }
        // a purchase begun in the App Store goes on from here, once the lock (if there is one) is open
        .task(id: plus.asked && !plus.busy && !(lockOnOpen && gate.locked)) { if !(lockOnOpen && gate.locked) { plus.carryOn() } }
    }
}
#endif
