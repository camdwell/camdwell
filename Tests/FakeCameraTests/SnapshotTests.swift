import Foundation
import Testing
@testable import CamKit

/// The snapshot library on its own: pictures go in, the clock is the test's, and a sweep is called rather than
/// waited for. What is on disk afterwards is looked at as files.
@Suite("The snapshot library")
struct SnapshotTests {
    final class Rig: @unchecked Sendable {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("camdwell-snaptest-\(UUID().uuidString)", isDirectory: true)
        private let lock = NSLock()
        private var now: Double
        private var limits: SnapshotLibrary.Keep

        init(start: Double = 1_796_145_000, days: Double = 30, bytes: Int64 = 2_000_000_000) { now = start; limits = .init(days: days, bytes: bytes) }
        var time: Double { lock.lock(); defer { lock.unlock() }; return now }
        func advance(_ s: Double) { lock.lock(); now += s; lock.unlock() }
        func keep(days: Double, bytes: Int64) { lock.lock(); limits = .init(days: days, bytes: bytes); lock.unlock() }
        var keep: SnapshotLibrary.Keep { lock.lock(); defer { lock.unlock() }; return limits }
        func library() -> SnapshotLibrary { SnapshotLibrary(folder: dir, keep: { [self] in keep }, clock: { [self] in time }, housekeeping: false) }
        func clean() { try? FileManager.default.removeItem(at: dir) }

        /// Every file under the library, as paths inside it.
        var files: [String] {
            var out = [String]()
            let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
            while let u = e?.nextObject() as? URL { out.append(String(u.path.dropFirst(dir.path.count + 1))) }
            return out.sorted()
        }
    }

    static func jpeg(_ n: Int) -> Data { Data([0xff, 0xd8]) + Data(repeating: 7, count: max(0, n - 2)) }

    @Test("a picture is filed by camera and UTC day, under a name that says when, what and which event")
    func names() throws {
        let rig = Rig()
        defer { rig.clean() }
        let lib = rig.library()
        let t = 1_796_145_000.0                                     // 2026-12-01 17:10:00 UTC
        let item = try #require(lib.save(Self.jpeg(500), camera: "CAM-1", label: "Big Dog", event: "0123456789abcdef", at: t + 0.7))
        #expect(item.id == "20261201T171000Z-big_dog-0123456789abcdef")
        #expect(item.label == "big_dog" && item.camera == "CAM-1" && item.event == "0123456789abcdef" && item.time == t && item.bytes == 500)
        #expect(rig.files.contains("CAM-1/2026-12-01/20261201T171000Z-big_dog-0123456789abcdef.jpg"))
        #expect(lib.file(item.id)?.path == rig.dir.appendingPathComponent("CAM-1/2026-12-01/\(item.id).jpg").path)
        #expect(lib.list().map(\.id) == [item.id])
        #expect(lib.totals.count == 1 && lib.totals.bytes == 500)

        // a camera id that would not make a plain folder name gets nothing written at all
        #expect(lib.save(Self.jpeg(10), camera: "../up", label: "person", event: "0123456789abcdef", at: t) == nil)
        #expect(lib.save(Self.jpeg(10), camera: "a/b", label: "person", event: "0123456789abcdef", at: t) == nil)
        #expect(lib.save(Self.jpeg(10), camera: "cam", label: "person", event: "../../etc", at: t) == nil)
        #expect(rig.files.count == 3)                               // the camera folder, its day, the one picture
    }

    @Test("only a name that is exactly one of the library's, and in it now, is found")
    func hostileNames() throws {
        let rig = Rig()
        defer { rig.clean() }
        let lib = rig.library()
        let item = try #require(lib.save(Self.jpeg(100), camera: "cam", label: "person", event: "00112233445566ff", at: rig.time))
        #expect(lib.file(item.id) != nil)
        for id in ["", "..", "../" + item.id, item.id + "/..", "..%2F..%2Fsettings.json", "%2e%2e%2f" + item.id, item.id.uppercased(),
                   item.id + ".jpg", "x" + item.id, item.id.replacingOccurrences(of: "person", with: "per/son"),
                   item.id.replacingOccurrences(of: "person", with: "per%2Fson"), item.id.replacingOccurrences(of: "person", with: ".."),
                   "20261302T003000Z-person-00112233445566ff",            // a thirteenth month
                   "20261202T003000Z-person-00112233445566f",             // an event of fifteen
                   "20261202T003000Z-person-00112233445566fg",
                   "20261202T003000Z-person-00112233445566fe"] {          // well formed, but not in the library
            #expect(lib.file(id) == nil, "\(id) was found")
        }
    }

    @Test("pictures older than the days kept go, and so do day folders left empty; nothing else is touched")
    func age() throws {
        let rig = Rig(days: 30)
        defer { rig.clean() }
        let lib = rig.library()
        let now = rig.time
        let old = try #require(lib.save(Self.jpeg(100), camera: "cam", label: "person", event: "000000000000000a", at: now - 40 * 86_400))
        let edge = try #require(lib.save(Self.jpeg(100), camera: "cam", label: "person", event: "000000000000000b", at: now - 29 * 86_400))
        let new = try #require(lib.save(Self.jpeg(100), camera: "other", label: "car", event: "000000000000000c", at: now))
        // things that are not the library's, even where it keeps its pictures
        let oldDay = rig.dir.appendingPathComponent("cam/" + Vault.stamp(old.time).day)
        let stranger = rig.dir.appendingPathComponent("cam/notes.txt")
        try Data("mine".utf8).write(to: stranger)
        let lookalike = rig.dir.appendingPathComponent("cam/2020-01-01/20200101T000000Z-person-0000000000000000.JPG")
        try FileManager.default.createDirectory(at: lookalike.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: lookalike)
        let misfiled = rig.dir.appendingPathComponent("cam/2020-01-02/20200101T000000Z-person-0000000000000000.jpg")
        try FileManager.default.createDirectory(at: misfiled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: misfiled)

        lib.sweep()
        #expect(lib.list().map(\.id) == [new.id, edge.id])
        #expect(!FileManager.default.fileExists(atPath: oldDay.path), "the emptied day folder is still there")
        for u in [stranger, lookalike, misfiled] { #expect(FileManager.default.fileExists(atPath: u.path), "\(u.lastPathComponent) was deleted") }
        #expect(lib.file(old.id) == nil)

        // two days on, the one that was 29 days old has gone too
        rig.advance(2 * 86_400)
        lib.sweep()
        #expect(lib.list().map(\.id) == [new.id])
    }

    @Test("the oldest pictures go until the rest fit in the size kept")
    func size() throws {
        let rig = Rig(days: 365, bytes: 2_500)
        defer { rig.clean() }
        let lib = SnapshotLibrary(folder: rig.dir, keep: { .init(days: 365, bytes: 1_000_000) }, clock: { rig.time }, housekeeping: false)
        var ids = [String]()
        for i in 0..<5 { ids.append(try #require(lib.save(Self.jpeg(1_000), camera: "cam", label: "person", event: String(format: "%016x", i), at: rig.time - Double(5 - i) * 60)).id) }
        #expect(lib.totals.count == 5)
        // the same folder seen through tighter limits: the sweep reads what is there, not what it was told of
        let tight = rig.library()
        #expect(tight.totals.count == 0)
        tight.sweep()
        #expect(tight.list().map(\.id) == Array(ids.suffix(2).reversed()))
        #expect(tight.totals.bytes == 2_000)
        #expect(rig.files.filter { $0.hasSuffix(".jpg") }.count == 2)

        // a smaller limit still, and then none to speak of
        rig.keep(days: 365, bytes: 1_000)
        tight.sweep()
        #expect(tight.list().map(\.id) == [ids[4]])
        rig.keep(days: 365, bytes: 0)
        tight.sweep()
        #expect(tight.totals.count == 0)
        #expect(rig.files == ["cam"])                               // the camera's folder stays; its emptied day does not
    }

    @Test("listing: newest first, by camera and time, and no more than asked")
    func listing() throws {
        let rig = Rig()
        defer { rig.clean() }
        let lib = rig.library()
        let t = rig.time
        for i in 0..<10 { lib.save(Self.jpeg(10), camera: i % 2 == 0 ? "a" : "b", label: "person", event: String(format: "%016x", i), at: t + Double(i)) }
        #expect(lib.list().count == 10)
        #expect(lib.list().first?.time == t + 9)
        #expect(lib.list(limit: 3).map(\.time) == [t + 9, t + 8, t + 7])
        #expect(lib.list(camera: "a").map(\.time) == [t + 8, t + 6, t + 4, t + 2, t])
        #expect(lib.list(from: t + 3, to: t + 5).map(\.time) == [t + 5, t + 4, t + 3])
    }
}
