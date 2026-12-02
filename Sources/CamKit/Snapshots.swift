import Foundation

/// The pictures that detections from outside make, kept apart from the timeline for a time of their own:
///
///     <folder>/<camera id>/<2026-12-01>/20261201T171105Z-person-0123456789abcdef.jpg
///
/// An event's own picture goes when the event does, which is when the recording it points into goes: on a small
/// disk that can be a day or two. The library keeps a copy of each for as long as asked (thirty days, unless told
/// otherwise), and never more than so much of the disk; whichever limit is reached first decides.
///
/// Times in names are UTC, so that they sort and mean the same on every machine. A picture's name is its id: the
/// moment, what was seen, and the event it belongs to. Nothing else is ever deleted here: a file whose name is not
/// one of ours, or that lies in a folder whose name is not, is left alone.
///
/// What is in the library is known from memory (`index`), so that a request never walks the disk. The sweep (at the
/// start and every ten minutes, on the library's own queue) walks it, deletes what has aged out or does not fit, and
/// puts what it found in place of the index; each picture saved is added as it is saved.
public final class SnapshotLibrary {

    /// One picture in the library.
    public struct Item: Equatable {
        public let id: String           // the file's name without ".jpg"
        public let camera: String
        public let label: String
        public let time: Double
        public let event: String
        public let bytes: Int64
    }

    /// How long and how much is kept.
    public struct Keep: Equatable {
        public var days: Double
        public var bytes: Int64
        public init(days: Double, bytes: Int64) { self.days = days; self.bytes = bytes }
    }

    public let folder: URL
    private let keep: () -> Keep
    private let clock: () -> Double
    private let work = DispatchQueue(label: "snapshots", qos: .utility)
    private var timer: DispatchSourceTimer?

    // Guarded by `lock`, which is only ever held to read or change these: never while the disk is used.
    private let lock = NSLock()
    private var index = [String: Item]()
    private var sweeping = false
    private var savedMeanwhile = [Item]()            // saved while a sweep was walking the disk, which may have missed them
    private var sweepAsked = false

    /// `keep` is asked at each sweep, so a change of settings needs nothing more than `sweepSoon()`. `clock` and
    /// `housekeeping` are for tests: without housekeeping nothing happens until `sweep()` is called.
    public init(folder: URL, keep: @escaping () -> Keep, clock: @escaping () -> Double = { Date().timeIntervalSince1970 }, housekeeping: Bool = true) {
        self.folder = folder
        self.keep = keep
        self.clock = clock
        guard housekeeping else { return }
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now(), repeating: 600)
        t.setEventHandler { [weak self] in self?.sweep() }
        t.resume()
        timer = t
    }

    deinit { timer?.cancel() }

    // MARK: names

    /// A camera's folder is named by its id; an id that would not make a plain folder name gets no library at all.
    static func safeCamera(_ c: String) -> Bool {
        (1...64).contains(c.utf8.count) && c.utf8.allSatisfy { isAlnum($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }
    }

    /// A label as it goes into a name: lower case, plain letters and digits, anything else made an underscore.
    static func nameLabel(_ l: String) -> String {
        let s = String(l.lowercased().unicodeScalars.prefix(40).map { c -> Character in
            c.isASCII && (isAlnum(UInt8(c.value)) || c == "-" || c == "_") ? Character(c) : "_" })
        return s.isEmpty ? "_" : s
    }

    private static func isAlnum(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 97 && b <= 122) || (b >= 65 && b <= 90)
    }

    /// What a picture's id says: its moment, label and event; nil for anything that is not exactly one of ours. The
    /// moment must be a real one, written the way this library writes it, so no two spellings name the same file.
    static func parse(_ id: String) -> (time: Double, label: String, event: String)? {
        let c = Array(id.utf8)
        // 16 for the moment, a dash, at least one for the label, a dash, 16 for the event
        guard c.count >= 35, c.count <= 74, c[16] == UInt8(ascii: "-"), c[c.count - 17] == UInt8(ascii: "-") else { return nil }
        let stamp = String(decoding: c[0..<16], as: UTF8.self)
        let label = String(decoding: c[17..<(c.count - 17)], as: UTF8.self)
        let event = String(decoding: c[(c.count - 16)...], as: UTF8.self)
        guard event.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }),
              label.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }),
              let t = Vault.moment(ofStamp: Substring(stamp)), Vault.stamp(t).time == stamp else { return nil }
        return (t, label, event)
    }

    /// Where a picture lives, given its camera and id (both already found to be ours).
    private func url(camera: String, id: String, time: Double) -> URL {
        folder.appendingPathComponent(camera, isDirectory: true).appendingPathComponent(Vault.stamp(time).day, isDirectory: true)
            .appendingPathComponent(id + ".jpg")
    }

    // MARK: saving and finding

    /// Keeps a copy of a detection's picture. Called where the picture was made, never on a request's thread.
    @discardableResult
    public func save(_ jpeg: Data, camera: String, label: String, event: String, at t: Double) -> Item? {
        let id = Vault.stamp(t).time + "-" + Self.nameLabel(label) + "-" + event.lowercased()
        guard Self.safeCamera(camera), let p = Self.parse(id) else { return nil }
        let u = url(camera: camera, id: id, time: p.time)
        let fm = FileManager.default
        guard (try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
              (try? jpeg.write(to: u, options: .atomic)) != nil else { return nil }
        let item = Item(id: id, camera: camera, label: p.label, time: p.time, event: p.event, bytes: Int64(jpeg.count))
        lock.lock()
        index[id] = item
        if sweeping { savedMeanwhile.append(item) }
        let used = index.values.reduce(Int64(0)) { $0 + $1.bytes }
        lock.unlock()
        // a burst of pictures between sweeps must not run far past the limit on a small disk
        if used > keep().bytes { sweepSoon() }
        return item
    }

    /// Pictures newest first, from memory.
    public func list(camera: String? = nil, from: Double? = nil, to: Double? = nil, limit: Int = 100) -> [Item] {
        lock.lock(); let all = Array(index.values); lock.unlock()
        let hits = all.filter { (camera == nil || $0.camera == camera) && (from == nil || $0.time >= from!) && (to == nil || $0.time <= to!) }
        return Array(hits.sorted { $0.time != $1.time ? $0.time > $1.time : $0.id > $1.id }.prefix(max(0, limit)))
    }

    /// How many pictures there are, and how much of the disk they take.
    public var totals: (count: Int, bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        return (index.count, index.values.reduce(Int64(0)) { $0 + $1.bytes })
    }

    /// The file of one picture, for an id that is exactly one of ours and in the library now; nil for anything else.
    /// The path is made from what the index holds, never from the text asked for.
    public func file(_ id: String) -> URL? {
        guard Self.parse(id) != nil else { return nil }
        lock.lock(); let item = index[id]; lock.unlock()
        guard let item, Self.safeCamera(item.camera) else { return nil }
        return url(camera: item.camera, id: item.id, time: item.time)
    }

    // MARK: the sweep

    /// A sweep on the library's own queue, soon; asking again before it has begun adds nothing.
    public func sweepSoon() {
        lock.lock(); let first = !sweepAsked; sweepAsked = true; lock.unlock()
        guard first else { return }
        work.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.sweepAsked = false; self.lock.unlock()
            self.sweep()
        }
    }

    /// Walks the library, deletes what is older than the days kept and then the oldest until the rest fits, removes
    /// day folders left empty, and makes what remains the index. The library's own queue, or a test, only.
    public func sweep() {
        lock.lock(); sweeping = true; savedMeanwhile = []; lock.unlock()
        let fm = FileManager.default
        var found = [Item]()
        var days = [URL]()
        // symbolic links are never followed: what lies elsewhere is not the library's to delete
        func entries(_ u: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true }
        }
        func isDir(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        for cam in entries(folder) where isDir(cam) && Self.safeCamera(cam.lastPathComponent) {
            for day in entries(cam) where isDir(day) && Self.isDay(day.lastPathComponent) {
                days.append(day)
                for f in entries(day) where f.pathExtension == "jpg" {
                    let id = String(f.lastPathComponent.dropLast(4))
                    // a file is ours only when its name is, and it lies in the day its name says
                    guard let p = Self.parse(id), Vault.stamp(p.time).day == day.lastPathComponent,
                          let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
                    found.append(Item(id: id, camera: cam.lastPathComponent, label: p.label, time: p.time, event: p.event, bytes: Int64(v.fileSize ?? 0)))
                }
            }
        }
        // by age first, then the oldest until the rest fits
        let k = keep(), now = clock()
        found.sort { $0.time != $1.time ? $0.time < $1.time : $0.id < $1.id }
        var gone = Set<String>()
        var total = found.reduce(Int64(0)) { $0 + $1.bytes }
        for item in found where item.time < now - k.days * 86_400 || total > k.bytes {
            let u = url(camera: item.camera, id: item.id, time: item.time)
            // a file that would not go still counts against the limit, and is tried again at the next sweep
            if (try? fm.removeItem(at: u)) == nil && fm.fileExists(atPath: u.path) { continue }
            gone.insert(item.id)
            total -= item.bytes
        }
        for d in days where ((try? fm.contentsOfDirectory(atPath: d.path)) ?? ["?"]).isEmpty { try? fm.removeItem(at: d) }
        var fresh = [String: Item]()
        for item in found where !gone.contains(item.id) { fresh[item.id] = item }
        lock.lock()
        for item in savedMeanwhile where !gone.contains(item.id) { fresh[item.id] = item }
        index = fresh
        sweeping = false
        savedMeanwhile = []
        lock.unlock()
    }

    /// A day folder's name: 2026-12-01.
    static func isDay(_ s: String) -> Bool {
        let c = Array(s.utf8)
        guard c.count == 10, c[4] == UInt8(ascii: "-"), c[7] == UInt8(ascii: "-") else { return false }
        return c.enumerated().allSatisfy { $0.offset == 4 || $0.offset == 7 || ($0.element >= 48 && $0.element <= 57) }
    }
}
