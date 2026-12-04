import Foundation
import Testing
@testable import CamKit
import CamDetect

/// The server's own detector: fetching its files, and the real thing looking at a real picture.
@Suite("The built-in detector", .serialized)
struct DetectorTests {
    static let env = ProcessInfo.processInfo.environment
    static var fixtures: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/detect", isDirectory: true) }
    static let ffmpeg = ["/usr/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }

    static func run(_ tool: String, _ args: [String]) -> (status: Int32, out: Data) {
        let p = Process(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, Data()) }
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, d)
    }

    /// A web server on 127.0.0.1 that hands out `files` by path and counts how often it was asked.
    static func serve(_ files: [String: Data], asked: ServerTests.Box) -> FakeListener? {
        FakeListener { c in
            guard let m = c.readMessage(timeout: 5) else { return }
            let path = m.head.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            asked.add(path)
            if let d = files[path] { c.write(Data("HTTP/1.1 200 OK\r\nContent-Length: \(d.count)\r\nConnection: close\r\n\r\n".utf8) + d) }
            else { c.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") }
            c.close()
        }
    }

    @Test("a file is fetched once, checked against its sum, and unpacked; a wrong file is never kept", .timeLimit(.minutes(2)))
    func fetching() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("camdwell-fetch-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        // an archive laid out as a library's release is: the library once, under a long name, and a short name pointing at it
        let pack = dir.appendingPathComponent("pack/onnxruntime-test/lib", isDirectory: true)
        try fm.createDirectory(at: pack, withIntermediateDirectories: true)
        let library = Data((0..<5000).map { UInt8($0 % 251) })
        try library.write(to: pack.appendingPathComponent("libonnxruntime.so.1.2.3"))
        try fm.createSymbolicLink(atPath: pack.appendingPathComponent("libonnxruntime.so").path, withDestinationPath: "libonnxruntime.so.1.2.3")
        try Data("small".utf8).write(to: pack.appendingPathComponent("libonnxruntime_providers_shared.so"))
        try Data("not it".utf8).write(to: pack.appendingPathComponent("other.so"))
        let tar = try #require(["/usr/bin/tar", "/bin/tar"].first { fm.isExecutableFile(atPath: $0) })
        let tgz = dir.appendingPathComponent("lib.tgz")
        #expect(Self.run(tar, ["-czf", tgz.path, "-C", dir.appendingPathComponent("pack").path, "onnxruntime-test"]).status == 0)
        let archive = try Data(contentsOf: tgz), model = Data("a model, as far as this test goes".utf8)
        let asked = ServerTests.Box()
        let web = try #require(Self.serve(["/lib.tgz": archive, "/model.onnx": model], asked: asked))
        defer { web.stop() }
        let base = "http://127.0.0.1:\(web.port)"
        let into = dir.appendingPathComponent("detector", isDirectory: true)
        let libPin = DetectorFiles.Pin(address: base + "/lib.tgz", sha256: sha256Hex(of: archive), inside: "libonnxruntime", keepAs: "libonnxruntime.so")
        let modelPin = DetectorFiles.Pin(address: base + "/model.onnx", sha256: sha256Hex(of: model), keepAs: "model.onnx")

        // both are fetched, the library is the one out of the archive, and nothing else is left lying about
        let got = try DetectorFiles.ready(folder: into, environment: [:], library: libPin, model: modelPin).get()
        #expect(got.library == into.appendingPathComponent("libonnxruntime.so").path && got.model == into.appendingPathComponent("model.onnx").path)
        #expect(try Data(contentsOf: URL(fileURLWithPath: got.library)) == library)
        #expect(try Data(contentsOf: URL(fileURLWithPath: got.model)) == model)
        #expect(Set(try fm.contentsOfDirectory(atPath: into.path)) == ["libonnxruntime.so", "libonnxruntime.so.sha256", "model.onnx", "model.onnx.sha256"])
        // a second time nothing is fetched
        let before = asked.all.count
        _ = try DetectorFiles.ready(folder: into, environment: [:], library: libPin, model: modelPin).get()
        #expect(asked.all.count == before && before == 2)

        // a file that is not the one written down is refused, and is not left where the detector would open it
        let wrong = dir.appendingPathComponent("wrong", isDirectory: true)
        let badPin = DetectorFiles.Pin(address: base + "/model.onnx", sha256: String(repeating: "0", count: 64), keepAs: "model.onnx")
        switch DetectorFiles.ready(folder: wrong, environment: [:], library: libPin, model: badPin) {
        case .success: Issue.record("a file with the wrong sum was taken")
        case .failure(let f): #expect(f.description.contains("SHA-256"))
        }
        #expect(!fm.fileExists(atPath: wrong.appendingPathComponent("model.onnx").path) && !fm.fileExists(atPath: wrong.appendingPathComponent("model.onnx.part").path))
        // an address that answers "not found", and one where nothing answers, are said plainly
        let gone = DetectorFiles.Pin(address: base + "/nothing", sha256: sha256Hex(of: model), keepAs: "m2.onnx")
        if case .failure(let f) = DetectorFiles.fetch(gone, into: wrong, what: "detection model") { #expect(f.description.contains("404")) } else { Issue.record("a missing file was taken") }
        let dead = DetectorFiles.Pin(address: "http://127.0.0.1:\(deadLoopbackPort())/x", sha256: sha256Hex(of: model), keepAs: "m3.onnx")
        if case .failure(let f) = DetectorFiles.fetch(dead, into: wrong, what: "detection model", timeout: 10) { #expect(f.description.contains("could not be fetched")) } else { Issue.record("nothing was taken for a file") }
        // an archive without the file wanted in it
        let empty = DetectorFiles.Pin(address: base + "/lib.tgz", sha256: sha256Hex(of: archive), inside: "libsomethingelse", keepAs: "x.so")
        if case .failure(let f) = DetectorFiles.fetch(empty, into: wrong, what: "detection library") { #expect(f.description.contains("was not in it")) } else { Issue.record("a file that is not there was found") }
        // all that is in that folder is the library, which was the right file; nothing of the refused ones
        #expect(Set((try? fm.contentsOfDirectory(atPath: wrong.path)) ?? []) == ["libonnxruntime.so", "libonnxruntime.so.sha256"])

        // files named by the person are used as they are and nothing is fetched; a name with no file behind it is said
        let asks = asked.all.count
        let named = try DetectorFiles.ready(folder: wrong, environment: [DetectorFiles.libraryVariable: got.library, DetectorFiles.modelVariable: got.model], library: nil, model: badPin).get()
        #expect(named.library == got.library && named.model == got.model && asked.all.count == asks)
        if case .failure(let f) = DetectorFiles.ready(folder: wrong, environment: [DetectorFiles.libraryVariable: "/nowhere/lib.so"], library: libPin, model: modelPin) { #expect(f.description.contains("CAMDWELL_ORT_LIB")) }
        else { Issue.record("a library that is not there was taken") }
        // with no library written down for this kind of machine, the person is told to name one
        if case .failure(let f) = DetectorFiles.ready(folder: wrong, environment: [:], library: nil, model: modelPin) { #expect(f.description.contains("CAMDWELL_ORT_LIB")) }
        else { Issue.record("a library was found from nowhere") }
    }

    @Test("a library that is not one, or is not there, is a plain failure and never a crash")
    func notALibrary() throws {
        #expect(throws: BuiltInDetector.Failure.self) { _ = try BuiltInDetector(library: "/nowhere/libonnxruntime.so", model: "/nowhere/model.onnx") }
        // a real shared library that is not ONNX Runtime
        #if canImport(Darwin)
        let others = ["/usr/lib/libz.dylib"]
        #else
        let others = ["/usr/lib/x86_64-linux-gnu/libz.so.1", "/usr/lib/aarch64-linux-gnu/libz.so.1", "/lib/x86_64-linux-gnu/libm.so.6", "/lib/aarch64-linux-gnu/libm.so.6"].filter { FileManager.default.fileExists(atPath: $0) }
        #endif
        let other = try #require(others.first, "no other shared library was found to try")
        do { _ = try BuiltInDetector(library: other, model: "/nowhere/model.onnx"); Issue.record("\(other) was taken for the detection library") }
        catch { #expect("\(error)".contains("not an ONNX Runtime library"), "\(error)") }
    }

    /// The picture: "Man Milwaukee art museum (Unsplash)" by Luke Porter, CC0 (public domain dedication), from
    /// https://commons.wikimedia.org/wiki/File:Man_Milwaukee_art_museum_(Unsplash).jpg, made smaller (640 x 427).
    /// It shows a man from behind, close, and a dark car across the road.
    @Test("the real detector: the real library and model find the person and the car in a real picture",
          .enabled(if: env["CAMDWELL_ORT_LIB"] != nil && env["CAMDWELL_DETECT_MODEL"] != nil, "set CAMDWELL_ORT_LIB and CAMDWELL_DETECT_MODEL to run it"), .timeLimit(.minutes(2)))
    func realDetector() throws {
        let ffmpeg = try #require(Self.ffmpeg, "FFmpeg is needed to open the test picture")
        let files = try DetectorFiles.ready(folder: FileManager.default.temporaryDirectory, environment: Self.env).get()
        // the model itself is the one written down, whatever it is called
        #expect(sha256Hex(of: try Data(contentsOf: URL(fileURLWithPath: files.model))) == DetectorFiles.model.sha256)
        let d = try BuiltInDetector(library: files.library, model: files.model, threads: 2)
        #expect(d.version.first?.isNumber == true)
        let (w, h) = (640, 426)
        let raw = Self.run(ffmpeg, ["-loglevel", "error", "-i", Self.fixtures.appendingPathComponent("person-and-car.jpg").path, "-vf", "scale=\(w):\(h)", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"]).out
        try #require(raw.count == w * h * 3)
        let things = try d.look(rgb: raw, width: w, height: h)
        let seen = Recognition.seen(things)
        let person = try #require(seen.first { $0.label == "person" }, "no person found: \(things)")
        // the man fills the left of the picture from his head down: x about 0.1...0.5, y about 0.17...1
        #expect(person.score > 0.7)
        #expect(person.box[0] < 0.2 && person.box[0] + person.box[2] > 0.4 && person.box[0] + person.box[2] < 0.65, "\(person)")
        #expect(person.box[1] > 0.1 && person.box[1] < 0.3 && person.box[3] > 0.6, "\(person)")
        // the car is across the road on the right: x about 0.78...0.98, y about 0.67...0.78
        let cars = things.filter { $0.kind == 2 }
        #expect(cars.contains { $0.x > 0.7 && $0.y > 0.6 && $0.y + $0.h < 0.85 }, "no car found where the car is: \(things)")
        // a plain grey picture has nothing in it, and a picture that is not whole is refused
        #expect(try d.look(rgb: Data(repeating: 128, count: w * h * 3), width: w, height: h).isEmpty)
        #expect(throws: BuiltInDetector.Failure.self) { _ = try d.look(rgb: Data(count: 10), width: w, height: h) }
        // looking again gives the same answer: nothing is left over from the picture before
        #expect(try d.look(rgb: raw, width: w, height: h) == things)
    }
}
