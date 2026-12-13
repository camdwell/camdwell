#if canImport(XCTest)
import XCTest
@testable import CamKit

final class WidgetShelfTests: XCTestCase {
    private var folder: URL!
    private var shelf: WidgetShelf!
    private let yard = WidgetShelf.Camera(id: "A1", name: "Yard", wall: "Home", open: true)
    private let gate = WidgetShelf.Camera(id: "B2", name: "Gate", wall: "Home", open: true)
    private let shed = WidgetShelf.Camera(id: "C3", name: "Shed", wall: "Farm", open: false)
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-shelf-\(UUID().uuidString)")
        shelf = WidgetShelf(folder: folder)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// The list is kept, and saying the same again changes nothing (the widgets are not drawn again for nothing).
    func testTheListIsKeptAndOnlyAChangeCounts() {
        XCTAssertEqual(shelf.read(), WidgetShelf.Index())
        XCTAssertTrue(shelf.set(cameras: [yard, gate, shed], locks: false))
        XCTAssertFalse(shelf.set(cameras: [yard, gate, shed], locks: false))
        XCTAssertEqual(shelf.read().cameras, [yard, gate, shed])
        var renamed = yard; renamed.name = "Back Yard"
        XCTAssertTrue(shelf.set(cameras: [renamed, gate, shed], locks: false))
        XCTAssertEqual(shelf.choices().map(\.name), ["Back Yard", "Gate"])      // one past the free limit is not offered
    }

    /// A picture is kept with its time, and only of a camera on the list.
    func testAPictureIsKeptWithItsTime() {
        shelf.set(cameras: [yard, gate], locks: false)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(shelf.keep(jpeg, of: "A1", at: when))
        XCTAssertEqual(shelf.taken("A1"), when)
        XCTAssertEqual(try? Data(contentsOf: shelf.picture("A1")), jpeg)
        XCTAssertFalse(shelf.keep(jpeg, of: "Z9", at: when))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.picture("Z9").path))
        XCTAssertEqual(shelf.shows("A1"), .picture(name: "Yard", file: shelf.picture("A1"), taken: when))
    }

    /// A camera that is removed takes its picture with it; so does a widget that is removed.
    func testPicturesGoWithTheirCameraOrWidget() {
        shelf.set(cameras: [yard, gate], locks: false)
        shelf.keep(jpeg, of: "A1", at: Date()); shelf.keep(jpeg, of: "B2", at: Date())
        XCTAssertTrue(shelf.set(cameras: [gate], locks: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.picture("A1").path))
        XCTAssertNil(shelf.taken("A1"))
        XCTAssertNotNil(shelf.taken("B2"))
        XCTAssertFalse(shelf.drop(except: ["B2"]))                               // it still has its widget
        XCTAssertTrue(shelf.drop(except: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.picture("B2").path))
        XCTAssertEqual(shelf.shows("B2"), .words(name: "Gate", why: .noPicture))
    }

    /// With Lock Camdwell on no picture is kept, those there are removed, and the widget shows the name only.
    func testTheLockKeepsNoPicture() {
        shelf.set(cameras: [yard], locks: false)
        shelf.keep(jpeg, of: "A1", at: Date())
        XCTAssertTrue(shelf.set(cameras: [yard], locks: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.picture("A1").path))
        XCTAssertFalse(shelf.keep(jpeg, of: "A1", at: Date()))
        XCTAssertEqual(shelf.shows("A1"), .words(name: "Yard", why: .locked))
        shelf.set(cameras: [yard], locks: false)
        XCTAssertEqual(shelf.shows("A1"), .words(name: "Yard", why: .noPicture))  // unlocked: nothing until the app sees it again
    }

    /// A camera past the free limit keeps no picture, and one that falls past it loses the picture it had.
    func testNoPictureOfACameraThatCannotBeOpened() {
        shelf.set(cameras: [yard, shed], locks: false)
        XCTAssertFalse(shelf.keep(jpeg, of: "C3", at: Date()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.picture("C3").path))
        shelf.keep(jpeg, of: "A1", at: Date())
        var shut = yard; shut.open = false
        XCTAssertTrue(shelf.set(cameras: [shut, shed], locks: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.picture("A1").path))
        XCTAssertEqual(shelf.shows("A1"), .words(name: "Yard", why: .plus))
    }

    /// What a widget shows when there is no picture to show, and why.
    func testWhatAWidgetShowsWithoutAPicture() {
        shelf.set(cameras: [yard, shed], locks: false)
        XCTAssertEqual(shelf.shows(nil), .words(name: "Camdwell", why: .unset))
        XCTAssertEqual(shelf.shows("Z9", fallback: "Old Cam"), .words(name: "Old Cam", why: .gone))
        XCTAssertEqual(shelf.shows("Z9"), .words(name: "Camdwell", why: .gone))
        XCTAssertEqual(shelf.shows("C3"), .words(name: "Shed", why: .plus))
        XCTAssertEqual(shelf.shows("A1"), .words(name: "Yard", why: .noPicture))
        // the time is known but the file has gone: no picture
        shelf.keep(jpeg, of: "A1", at: Date())
        try? FileManager.default.removeItem(at: shelf.picture("A1"))
        XCTAssertEqual(shelf.shows("A1"), .words(name: "Yard", why: .noPicture))
        for why in [WidgetShelf.Why.unset, .gone, .plus, .locked, .noPicture] { XCTAssertFalse(why.words.isEmpty) }
    }

    /// A new picture is due when there is none, and then every five minutes.
    func testWhenAPictureIsDue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(WidgetShelf.due(taken: nil, now: now))
        XCTAssertFalse(WidgetShelf.due(taken: now.addingTimeInterval(-299), now: now))
        XCTAssertTrue(WidgetShelf.due(taken: now.addingTimeInterval(-300), now: now))
        XCTAssertTrue(WidgetShelf.due(taken: now.addingTimeInterval(60), now: now))     // the clock was set back
    }

    /// Pictures are kept small, in their own shape, and never enlarged.
    func testPicturesAreKeptSmall() {
        XCTAssertTrue(WidgetShelf.fit(width: 1920, height: 1080) == (800, 450))
        XCTAssertTrue(WidgetShelf.fit(width: 1080, height: 1920) == (450, 800))
        XCTAssertTrue(WidgetShelf.fit(width: 640, height: 360) == (640, 360))
        XCTAssertTrue(WidgetShelf.fit(width: 4000, height: 10) == (800, 2))
        XCTAssertTrue(WidgetShelf.fit(width: 0, height: 100) == (0, 0))
    }

    /// The tap's address names the camera, and nothing else is taken for one.
    func testTheTapNamesTheCamera() {
        let id = UUID()
        XCTAssertEqual(WidgetShelf.camera(from: WidgetShelf.link(id.uuidString)), id)
        XCTAssertNil(WidgetShelf.camera(from: URL(string: "camdwell://wall/\(id.uuidString)")!))
        XCTAssertNil(WidgetShelf.camera(from: URL(string: "https://camera/\(id.uuidString)")!))
        XCTAssertNil(WidgetShelf.camera(from: URL(string: "camdwell://camera/not-a-camera")!))
        XCTAssertNil(WidgetShelf.camera(from: URL(string: "camdwell://camera/\(id.uuidString)/more")!))
        XCTAssertNil(WidgetShelf.camera(from: URL(string: "camdwell://camera")!))
    }

    /// The time is written by the clock for today, with the weekday this week, with the date before that.
    func testHowOldAPictureIs() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 9))!
        XCTAssertEqual(WidgetShelf.age(taken: now.addingTimeInterval(-3600), now: now, calendar: cal), .today)
        XCTAssertEqual(WidgetShelf.age(taken: now.addingTimeInterval(-10 * 3600), now: now, calendar: cal), .thisWeek)   // yesterday evening
        XCTAssertEqual(WidgetShelf.age(taken: now.addingTimeInterval(-6 * 86400), now: now, calendar: cal), .thisWeek)
        XCTAssertEqual(WidgetShelf.age(taken: now.addingTimeInterval(-7 * 86400), now: now, calendar: cal), .older)
        XCTAssertEqual(WidgetShelf.age(taken: now.addingTimeInterval(2 * 86400), now: now, calendar: cal), .older)       // a clock set back
    }

    /// One of today's pictures says how many hours old it is from one hour on, and the widget is drawn again at
    /// each hour so that stays true.
    func testAnOldPictureSaysItsAge() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let taken = Date(timeIntervalSince1970: 1_800_000_000)            // 15 Jan 2027 08:00 UTC
        XCTAssertNil(WidgetShelf.hoursOld(taken: taken, now: taken.addingTimeInterval(59 * 60), calendar: cal))
        XCTAssertEqual(WidgetShelf.hoursOld(taken: taken, now: taken.addingTimeInterval(61 * 60), calendar: cal), 1)
        XCTAssertEqual(WidgetShelf.hoursOld(taken: taken, now: taken.addingTimeInterval(5.5 * 3600), calendar: cal), 5)
        XCTAssertNil(WidgetShelf.hoursOld(taken: taken, now: taken.addingTimeInterval(17 * 3600), calendar: cal))   // the next day
        let steps = WidgetShelf.ageSteps(taken: taken, now: taken.addingTimeInterval(2.5 * 3600))
        XCTAssertEqual(steps.count, 22)
        XCTAssertEqual(steps.first, taken.addingTimeInterval(3 * 3600 + 1))
        XCTAssertEqual(WidgetShelf.hoursOld(taken: taken, now: steps[0], calendar: cal), 3)
    }

    /// A picture the index does not know of (a write cut short, an index that could not be read) is removed the
    /// next time the folder is brought into step, with the lock on or off.
    func testAStrayPictureIsRemoved() throws {
        let shelf = WidgetShelf(folder: FileManager.default.temporaryDirectory.appendingPathComponent("claude-shelf-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: shelf.folder) }
        let cams = [WidgetShelf.Camera(id: "A1", name: "Yard", wall: "Home", open: true)]
        shelf.set(cameras: cams, locks: false)
        XCTAssertTrue(shelf.keep(Data([1, 2, 3]), of: "A1", at: Date()))
        try Data([9]).write(to: shelf.picture("ZZ"))                    // nothing in the index says this is here
        XCTAssertFalse(shelf.set(cameras: cams, locks: false))          // nothing changed, and still it is tidied
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.picture("ZZ").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shelf.picture("A1").path))
        try Data([9]).write(to: shelf.picture("ZZ"))
        XCTAssertFalse(shelf.drop(except: ["A1"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.picture("ZZ").path))
        // an index that cannot be read: every picture is a stray
        try Data("not json".utf8).write(to: shelf.folder.appendingPathComponent("index.json"))
        shelf.set(cameras: cams, locks: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelf.picture("A1").path))
    }

    #if canImport(Darwin)
    /// The folder is kept out of the device's backups.
    func testTheFolderIsNotBackedUp() throws {
        let shelf = WidgetShelf(folder: FileManager.default.temporaryDirectory.appendingPathComponent("claude-shelf-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: shelf.folder) }
        shelf.set(cameras: [WidgetShelf.Camera(id: "A1", name: "Yard", wall: "Home", open: true)], locks: false)
        XCTAssertEqual(try shelf.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }
    #endif
}
#endif
