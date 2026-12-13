import Foundation

/// What the app leaves for its Home Screen widgets, in the folder the app and its widgets share: the camera names
/// (never a login or an address), whether the app locks itself, and for each camera that has a widget one small
/// picture with the time it was taken. A widget is not live: it shows the last picture the app itself saw.
/// Plain files and values only, so the rules can be tested anywhere.
public struct WidgetShelf: Sendable {
    /// The shared folder's name with Apple (an App Group). On a Mac, an app that is not from the App Store names its
    /// group after its developer team, which is what lets macOS hand the folder over without asking the person.
    #if os(macOS)
    public static let group = "264RG4C7C6.group.com.stephentemkin.camdwell"
    #else
    public static let group = "group.com.stephentemkin.camdwell"
    #endif
    /// The widget's kind, as the system knows it.
    public static let kind = "CameraWidget"
    /// The Lock Screen widget's kind: a way in to a camera, without a picture, so no picture is kept for it.
    public static let buttonKind = "CameraButton"

    public struct Camera: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var wall: String
        /// False for a camera past the free limit without Camdwell Plus: it cannot be opened, so it is not offered.
        public var open: Bool
        public init(id: String, name: String, wall: String, open: Bool) { self.id = id; self.name = name; self.wall = wall; self.open = open }
    }

    public struct Index: Codable, Equatable, Sendable {
        public var cameras = [Camera]()
        /// Lock Camdwell is on: the widgets show names only, and no picture is kept.
        public var locks = false
        /// When each kept picture was taken (camera id to seconds since 1970).
        public var taken = [String: Double]()
        public init() {}
    }

    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    var indexFile: URL { folder.appendingPathComponent("index.json") }
    /// Where a camera's picture is kept.
    public func picture(_ id: String) -> URL { folder.appendingPathComponent("\(id).jpg") }

    public func read() -> Index {
        guard let d = try? Data(contentsOf: indexFile) else { return Index() }
        return (try? JSONDecoder().decode(Index.self, from: d)) ?? Index()
    }

    private func write(_ index: Index) {
        makeFolder()
        if let d = try? JSONEncoder().encode(index) { try? d.write(to: indexFile, options: .atomic) }
    }

    /// The folder, made if it is not there, and kept out of the device's backups: a camera's picture stays on the
    /// device it was taken on.
    private func makeFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if canImport(Darwin)
        var f = folder
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? f.setResourceValues(v)
        #endif
    }

    /// Removes any picture in the folder that the index does not know of: one left by a write that was cut short,
    /// or by an index that could not be read. Such a picture is never shown, and is not left lying either.
    private func tidy(_ index: Index) {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "jpg" {
            if index.taken[f.deletingPathExtension().lastPathComponent] == nil { try? fm.removeItem(at: f) }
        }
    }

    /// The camera list and the lock, as they stand now. Pictures of cameras that have gone, or that can no longer be
    /// opened, are removed, and with the lock on every picture is. Returns true when anything changed: the widgets are then to be drawn again.
    @discardableResult public func set(cameras: [Camera], locks: Bool) -> Bool {
        var index = read()
        let before = index
        index.cameras = cameras
        index.locks = locks
        let open = Set(cameras.filter(\.open).map(\.id))
        for id in index.taken.keys where locks || !open.contains(id) { forget(id, in: &index) }
        tidy(index)
        guard index != before else { return false }
        write(index)
        return true
    }

    /// Keeps a camera's picture (JPEG) and when it was taken. Nothing is kept while the app locks itself, or of a
    /// camera that is not on the list or cannot be opened.
    @discardableResult public func keep(_ jpeg: Data, of id: String, at when: Date) -> Bool {
        var index = read()
        guard !index.locks, index.cameras.contains(where: { $0.id == id && $0.open }) else { return false }
        makeFolder()
        guard (try? jpeg.write(to: picture(id), options: .atomic)) != nil else { return false }
        index.taken[id] = when.timeIntervalSince1970
        write(index)
        return true
    }

    /// Removes the pictures of cameras that have no widget (any more). Returns true when one was removed.
    @discardableResult public func drop(except wanted: Set<String>) -> Bool {
        var index = read()
        let gone = index.taken.keys.filter { !wanted.contains($0) }
        guard !gone.isEmpty else { tidy(index); return false }
        for id in gone { forget(id, in: &index) }
        tidy(index)
        write(index)
        return true
    }

    private func forget(_ id: String, in index: inout Index) {
        index.taken[id] = nil
        try? FileManager.default.removeItem(at: picture(id))
    }

    /// When a camera's picture was last kept.
    public func taken(_ id: String) -> Date? { read().taken[id].map { Date(timeIntervalSince1970: $0) } }

    /// Whether a camera with a widget should have a new picture kept now: when it has none, and then every few minutes.
    public static func due(taken: Date?, now: Date, every: TimeInterval = 300) -> Bool {
        guard let taken else { return true }
        return now.timeIntervalSince(taken) >= every || taken > now
    }

    /// The size to keep a picture at: its longer side at most `longest`, its shape unchanged, never enlarged.
    public static func fit(width: Int, height: Int, longest: Int = 800) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (0, 0) }
        let long = max(width, height)
        guard long > longest else { return (width, height) }
        let scale = Double(longest) / Double(long)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    // MARK: what a widget shows

    public enum Why: Equatable {
        /// No camera has been chosen for the widget yet.
        case unset
        /// The camera was removed from Camdwell.
        case gone
        /// Past the free limit without Camdwell Plus.
        case plus
        /// Lock Camdwell is on.
        case locked
        /// The app has not seen this camera since the widget was added. Only cameras on the wall in front, or shown
        /// large, are seen, so the words ask for the camera itself: a touch on the widget opens it.
        case noPicture

        /// The words under the name. Short: a small widget has room for two lines.
        public var words: String {
            switch self {
            case .unset: return "Touch and hold to choose a camera."
            case .gone: return "This camera is no longer in Camdwell."
            case .plus: return "Needs Camdwell Plus."
            case .locked: return "Lock Camdwell is on. Touch to open."
            case .noPicture: return "Open this camera once to show its picture."
            }
        }
    }

    public enum Shows: Equatable {
        case picture(name: String, file: URL, taken: Date)
        case words(name: String, why: Why)
    }

    /// What the widget of this camera shows. `fallback`: the name the widget was set up with, for a camera that has gone.
    public func shows(_ id: String?, fallback: String = "") -> Shows {
        guard let id else { return .words(name: "Camdwell", why: .unset) }
        let index = read()
        guard let cam = index.cameras.first(where: { $0.id == id }) else { return .words(name: fallback.isEmpty ? "Camdwell" : fallback, why: .gone) }
        if !cam.open { return .words(name: cam.name, why: .plus) }
        if index.locks { return .words(name: cam.name, why: .locked) }
        guard let t = index.taken[id], FileManager.default.fileExists(atPath: picture(id).path) else { return .words(name: cam.name, why: .noPicture) }
        return .picture(name: cam.name, file: picture(id), taken: Date(timeIntervalSince1970: t))
    }

    /// The cameras a widget may be set to: those that can be opened.
    public func choices() -> [Camera] { read().cameras.filter(\.open) }

    // MARK: the tap

    /// The address a tap on a camera's widget opens: the app shows that camera large.
    public static func link(_ id: String) -> URL { URL(string: "camdwell://camera/\(id)")! }

    /// The camera a widget's address asks for; nil for anything else.
    public static func camera(from url: URL) -> UUID? {
        guard url.scheme?.lowercased() == "camdwell", url.host?.lowercased() == "camera" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 1 else { return nil }
        return UUID(uuidString: parts[0])
    }

    /// How many whole hours old one of today's pictures is, from one hour on; nil when it is newer, or not today's
    /// (the weekday or date then says it).
    public static func hoursOld(taken: Date, now: Date, calendar: Calendar = .current) -> Int? {
        guard age(taken: taken, now: now, calendar: calendar) == .today else { return nil }
        let h = Int(now.timeIntervalSince(taken) / 3600)
        return h >= 1 ? h : nil
    }

    /// The moments after `now` at which a picture's age in hours changes, for a day from when it was taken: a
    /// widget is drawn again at each, so "2 h ago" does not stay on a picture that is five hours old.
    public static func ageSteps(taken: Date, now: Date) -> [Date] {
        (1...24).map { taken.addingTimeInterval(Double($0) * 3600 + 1) }.filter { $0 > now }
    }

    /// How the time a picture was taken is written, given the time now: the clock time for today, with the weekday
    /// within the last week, and with the date before that.
    public enum Age: Equatable { case today, thisWeek, older }
    public static func age(taken: Date, now: Date, calendar: Calendar = .current) -> Age {
        if calendar.isDate(taken, inSameDayAs: now) { return .today }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: taken), to: calendar.startOfDay(for: now)).day ?? 99
        return days >= 0 && days < 7 ? .thisWeek : .older
    }
}
