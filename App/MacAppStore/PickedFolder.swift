import AppKit

/// The App Store's copy of Camdwell runs in Apple's sandbox: a folder the person picked can be reached only while
/// Camdwell is open, unless macOS is asked for a bookmark to it. This keeps that bookmark for the recordings folder,
/// so an external disk or a share is recorded to again after Camdwell, or the Mac, has been restarted.
enum PickedFolder {
    private static let key = "recFolderBookmark"
    /// The folder being reached through a bookmark now (main thread).
    private static var open: URL?
    private static var watch: Timer?
    private static var looking = false
    private static var mounts = [NSObjectProtocol]()

    /// Remembers a folder just picked in an open panel. Throws when macOS gives no bookmark for it.
    static func remember(_ u: URL) throws {
        let d = try u.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        forget()
        UserDefaults.standard.set(d, forKey: key)
        _ = resolve()
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: key)
        guard let was = open else { return }
        open = nil
        // the recorder is still closing its files there
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { was.stopAccessingSecurityScopedResource() }
    }

    /// Reaches the remembered folder again, at launch. nil when there is none, or its disk is not connected. For as long
    /// as Camdwell is open, a disk that goes away and comes back is reached anew, and `back` is told.
    static func restore(_ back: @escaping (URL) -> Void) -> URL? {
        let n = NSWorkspace.shared.notificationCenter
        if mounts.isEmpty {
            mounts = [
                n.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { look(back) }
                },
                n.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { _ in look(back) },
            ]
            // (a share can come and go without either being said)
            watch = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in look(back) }
        }
        return resolve()
    }

    private static func look(_ back: @escaping (URL) -> Void) {
        guard let u = open else { if let u = resolve() { back(u) }; return }
        guard !looking else { return }
        looking = true
        // asked away from the main thread: a share that has stopped answering can hold a question for a long time
        DispatchQueue.global(qos: .utility).async {
            let there = access(u.path, R_OK) == 0
            DispatchQueue.main.async {
                looking = false
                guard !there, open == u else { return }
                // gone: what macOS allowed is given up, as it is worth nothing when the disk comes back
                u.stopAccessingSecurityScopedResource(); open = nil
                if let u = resolve() { back(u) }
            }
        }
    }

    private static func resolve() -> URL? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        // never a password question or a share connected behind the person's back
        guard let u = try? URL(resolvingBookmarkData: d, options: [.withSecurityScope, .withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
              u.startAccessingSecurityScopedResource() else { return nil }
        guard FileManager.default.fileExists(atPath: u.path) else { u.stopAccessingSecurityScopedResource(); return nil }
        open = u
        if stale, let fresh = try? u.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) { UserDefaults.standard.set(fresh, forKey: key) }
        return u
    }
}
