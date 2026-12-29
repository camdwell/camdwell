import Foundation
import CamKit

/// The Mac app's view of the recording. The recording itself (files, indexes, clearing out old video) is in CamKit's
/// `Recording`, shared with the Linux server; this adds what is particular to the app: its settings, and telling
/// the interface when something changes.
final class Recorder: ObservableObject {
    static let shared = Recorder()
    typealias Frame = Recording.Frame
    typealias Place = Recording.Place

    private let core: Recording
    /// False while the chosen disk is not connected: nothing is recorded then.
    @Published private(set) var available = true
    /// A sentence for the user when something about the recording needs their attention; empty otherwise.
    @Published private(set) var notice = ""

    #if STORE
    /// A folder of its own: the copy of Camdwell from the website may be recording on this Mac too, and each clears out
    /// the old video it finds in its folder.
    static let folderName = "Camdwell Recordings (App Store).noindex"
    #else
    static let folderName = "Camdwell Recordings.noindex"
    #endif

    static var defaultFolder: URL {
        // (in the App Store's sandbox the Movies folder is reached through a link: the person is shown where it really is)
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath().appendingPathComponent(folderName, isDirectory: true)
    }

    /// The folder for a place the user picked. Recordings go in a folder of their own whose name ends in ".noindex",
    /// which keeps Spotlight from indexing thousands of video pieces.
    static func folder(inside picked: URL) -> URL {
        picked.lastPathComponent.hasSuffix(".noindex") ? picked : picked.appendingPathComponent(folderName, isDirectory: true)
    }

    static func reserve(total: Int64) -> Int64 { Recording.reserve(total: total) }

    private init() {
        let d = UserDefaults.standard
        let fm = FileManager.default
        // the first version kept its recording in the Caches folder: that is no longer used
        try? fm.removeItem(at: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Camdwell/rec"))
        #if STORE
        // the picked folder must be reached again before anything looks at it. A disk connected later, or a folder that
        // was moved meanwhile, is taken up then.
        let picked = PickedFolder.restore { u in
            let f = Recorder.folder(inside: u)
            if f.path != d.string(forKey: "recFolder") { Recorder.shared.use(folder: f) }
        }
        if let picked { let f = Recorder.folder(inside: picked).path; if f != d.string(forKey: "recFolder") { d.set(f, forKey: "recFolder"); d.set(f, forKey: "recFolderUsed") } }
        #endif
        let folder = d.string(forKey: "recFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Recorder.defaultFolder
        // a folder that has been recorded to before must still be there; the default folder on this Mac may always be made
        let usedBefore = d.string(forKey: "recFolder") != nil && d.string(forKey: "recFolderUsed") == folder.path
        core = Recording(folder: folder, usedBefore: usedBefore, days: { max(UserDefaults.standard.double(forKey: "recDays"), 0.04) })
        available = core.available; notice = core.notice
        core.onState = { [weak self] a, n in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.available != a { self.available = a }
                if self.notice != n { self.notice = n }
            }
        }
        if core.markerFound { d.set(folder.path, forKey: "recFolderUsed") }
    }

    /// Moves recording to another folder (nil = back to this Mac's Movies folder). What was recorded before stays where it is.
    func use(folder: URL?) {
        let d = UserDefaults.standard
        if let folder { d.set(folder.path, forKey: "recFolder"); d.set(folder.path, forKey: "recFolderUsed") }
        else { d.removeObject(forKey: "recFolder"); d.removeObject(forKey: "recFolderUsed") }
        core.use(folder: folder ?? Recorder.defaultFolder)
    }

    var bytesOnDisk: Int64 { core.bytesOnDisk }
    var place: Place { core.place }
    func bytesPerDay() -> Int64? { core.bytesPerDay() }
    func params(_ id: String, _ codec: RTSPClient.Codec, _ sets: [Data]) { core.params(id, codec, sets) }
    func append(_ id: String, _ nals: [Data], key: Bool) { core.append(id, nals, key: key) }
    func keyframe(_ id: String, atOrBefore t: Double) -> Frame? { core.keyframe(id, atOrBefore: t) }
    func next(_ id: String, after f: Frame) -> Frame? { core.next(id, after: f) }
    func paramSet(_ id: String, _ pv: Int16) -> (RTSPClient.Codec, [Data])? { core.paramSet(id, pv) }
    func url(_ id: String, _ chunk: Int32) -> URL { core.url(id, chunk) }
    func start() -> Double { core.start() }
    /// A camera's recording between two moments, in the ten-minute pieces it is kept in (for the Recordings window).
    func pieces(_ id: String, from: Double, to: Double) -> [(start: Double, end: Double, bytes: Int64)] { core.pieces(id, from: from, to: to) }
    func wipe() { core.wipe() }
    func appendAudio(_ id: String, _ f: AudioFormat, _ d: Data) { core.appendAudio(id, f, d) }
    func soundReader(_ id: String, from t: Double) -> Recording.SoundReader { core.soundReader(id, from: t) }
}
