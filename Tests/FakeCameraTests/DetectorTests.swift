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

    /// A web server on 127.0.0.1 that hands out `files` by path, whole or the part asked for ("Range: bytes=a-b" or
    /// "bytes=-n" for the last n), and notes what it was asked: the path, and the range after a space.
    /// A path in `whole` is always given whole, as a server that knows nothing of parts would.
    static func serve(_ files: [String: Data], whole: Set<String> = [], asked: ServerTests.Box) -> FakeListener? {
        FakeListener { c in
            guard let m = c.readMessage(timeout: 5) else { return }
            let path = m.head.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let range = m.head.split(whereSeparator: \.isNewline).first { $0.lowercased().hasPrefix("range:") }.map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
            asked.add(path + (range.map { " " + $0 } ?? ""))
            guard let d = files[path] else { c.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); c.close(); return }
            if let range, !whole.contains(path), range.hasPrefix("bytes=") {
                let r = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
                var from = 0, to = d.count - 1
                if r.count == 2, r[0].isEmpty, let n = Int(r[1]) { from = max(d.count - n, 0) }
                else if r.count == 2, let a = Int(r[0]) { from = a; to = min(Int(r[1]) ?? to, to) }
                if from <= to, from < d.count {
                    c.write(Data("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes \(from)-\(to)/\(d.count)\r\nContent-Length: \(to - from + 1)\r\nConnection: close\r\n\r\n".utf8) + d.subdata(in: from..<(to + 1)))
                } else { c.write("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") }
            } else { c.write(Data("HTTP/1.1 200 OK\r\nContent-Length: \(d.count)\r\nConnection: close\r\n\r\n".utf8) + d) }
            c.close()
        }
    }

    @Test("a model asked for by name, with CAMDWELL_FETCH_REAL=1: the wide YOLOX-S arrives from Camdwell's own release, is the file expected, and a name nobody gave a model is taken for a path", .enabled(if: ProcessInfo.processInfo.environment["CAMDWELL_FETCH_REAL"] == "1"), .timeLimit(.minutes(10)))
    func fetchingAModelByName() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("camdwell-named-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let lib = dir.appendingPathComponent("lib").path
        fm.createFile(atPath: lib, contents: Data([1]))
        let got = try DetectorFiles.ready(folder: dir, environment: [DetectorFiles.libraryVariable: lib, DetectorFiles.modelVariable: " YOLOX-S "]).get()
        #expect(got.model == dir.appendingPathComponent("yolox_s_640x384.onnx").path)
        #expect(sha256Hex(of: try Data(contentsOf: URL(fileURLWithPath: got.model))) == DetectorFiles.wideModel.sha256)
        let wrong = DetectorFiles.ready(folder: dir, environment: [DetectorFiles.libraryVariable: lib, DetectorFiles.modelVariable: "yolox-xl"])
        if case .success = wrong { Issue.record("a name without a model was taken for one") }
    }

    @Test("from the real addresses, when asked for with CAMDWELL_FETCH_REAL=1: the library and the model arrive and are the files expected", .enabled(if: ProcessInfo.processInfo.environment["CAMDWELL_FETCH_REAL"] == "1"), .timeLimit(.minutes(10)))
    func fetchingForReal() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("camdwell-real-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        if let pin = DetectorFiles.library { _ = try DetectorFiles.fetch(pin, into: dir, what: "detection library").get() }
        _ = try DetectorFiles.fetch(DetectorFiles.model, into: dir, what: "detection model").get()
    }

    @Test("the library is fetched as one file out of a zip archive, by parts; each file is checked by its own sum, kept or new; a wrong file is never kept", .timeLimit(.minutes(2)))
    func fetching() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("camdwell-fetch-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        // an archive laid out as the library's package is, made by a zip program that is not Camdwell's own: the
        // library deep inside, among much else that is larger
        let pack = dir.appendingPathComponent("pack", isDirectory: true), native = pack.appendingPathComponent("runtimes/linux-x64/native", isDirectory: true)
        try fm.createDirectory(at: native, withIntermediateDirectories: true)
        let library = Data((0..<300_000).map { UInt8(truncatingIfNeeded: ($0 % 251) ^ ($0 / 1000)) })
        try library.write(to: native.appendingPathComponent("libonnxruntime.so"))
        try Data("small".utf8).write(to: native.appendingPathComponent("libonnxruntime_providers_shared.so"))
        var noise = [UInt8](repeating: 0, count: 2_000_000), x: UInt32 = 1
        for i in noise.indices { x = x &* 1_664_525 &+ 1_013_904_223; noise[i] = UInt8(x >> 24) }
        try fm.createDirectory(at: pack.appendingPathComponent("zz"), withIntermediateDirectories: true)
        try Data(noise).write(to: pack.appendingPathComponent("zz/much-else.bin"))             // after the library in the archive: the end read first holds none of it
        let python = try #require(["/usr/bin/python3", "/usr/local/bin/python3", "/opt/homebrew/bin/python3", "/bin/python3"].first { fm.isExecutableFile(atPath: $0) }, "python3 is needed to make the test's zip archive")
        let zip = dir.appendingPathComponent("pack.nupkg")
        let made = "import sys,zipfile,os\nz=zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_DEFLATED)\nfor d,_,fs in sorted(os.walk(sys.argv[2])):\n  for f in sorted(fs): z.write(os.path.join(d,f),os.path.relpath(os.path.join(d,f),sys.argv[2]))\nz.close()\n"
        #expect(Self.run(python, ["-I", "-c", made, zip.path, pack.path]).status == 0)
        let archive = try Data(contentsOf: zip), model = Data("a model, as far as this test goes".utf8)
        try #require(archive.count > 2_000_000)
        let asked = ServerTests.Box()
        let web = try #require(Self.serve(["/pack.nupkg": archive, "/whole.nupkg": archive, "/model.onnx": model], whole: ["/whole.nupkg"], asked: asked))
        defer { web.stop() }
        let base = "http://127.0.0.1:\(web.port)"
        let into = dir.appendingPathComponent("detector", isDirectory: true)
        let inside = "runtimes/linux-x64/native/libonnxruntime.so"
        // the sum written down is of the library itself, not of the archive
        let libPin = DetectorFiles.Pin(address: base + "/pack.nupkg", sha256: sha256Hex(of: library), inside: inside, keepAs: "libonnxruntime.so")
        let modelPin = DetectorFiles.Pin(address: base + "/model.onnx", sha256: sha256Hex(of: model), keepAs: "model.onnx")

        // both are fetched, the library is the one out of the archive, and nothing else is left lying about
        let got = try DetectorFiles.ready(folder: into, environment: [:], library: libPin, model: modelPin).get()
        #expect(got.library == into.appendingPathComponent("libonnxruntime.so").path && got.model == into.appendingPathComponent("model.onnx").path)
        #expect(try Data(contentsOf: URL(fileURLWithPath: got.library)) == library)
        #expect(try Data(contentsOf: URL(fileURLWithPath: got.model)) == model)
        #expect(Set(try fm.contentsOfDirectory(atPath: into.path)) == ["libonnxruntime.so", "model.onnx"])
        // the archive was never asked for whole: its end, then the library's heading and bytes (the list was in the
        // end already), a small part of the 2 MB in all
        let parts = asked.all.filter { $0.hasPrefix("/pack.nupkg") }
        #expect(parts.count == 3 && parts.allSatisfy { $0.contains(" bytes=") } && parts.first == "/pack.nupkg bytes=-\(Zip.tailLength)", "\(parts)")
        let lengths = parts.dropFirst().compactMap { p -> Int? in
            let r = p.split(separator: "=").last?.split(separator: "-").compactMap { Int($0) } ?? []
            return r.count == 2 ? r[1] - r[0] + 1 : nil
        }
        #expect(lengths.count == 2 && lengths.reduce(0, +) < 200_000, "\(parts)")
        // a second time nothing is fetched
        let before = asked.all.count
        _ = try DetectorFiles.ready(folder: into, environment: [:], library: libPin, model: modelPin).get()
        #expect(asked.all.count == before && before == 4)

        // a kept file that has been changed is found out at the next start, by its own sum, and fetched afresh;
        // a mark file from an earlier version of Camdwell saying all is well changes nothing, and is cleared away
        var spoiled = library; spoiled[1000] ^= 1
        try spoiled.write(to: URL(fileURLWithPath: got.library))
        try libPin.sha256.write(to: into.appendingPathComponent("libonnxruntime.so.sha256"), atomically: true, encoding: .utf8)
        _ = try DetectorFiles.ready(folder: into, environment: [:], library: libPin, model: modelPin).get()
        #expect(asked.all.count == before)                                   // within one run it is not worked out again
        DetectorFiles.forgetChecks()                                         // as a new start does
        _ = try DetectorFiles.ready(folder: into, environment: [:], library: libPin, model: modelPin).get()
        #expect(try Data(contentsOf: URL(fileURLWithPath: got.library)) == library)
        #expect(asked.all.count == before + 3)                               // the library again; the model was sound and was left alone
        #expect(Set(try fm.contentsOfDirectory(atPath: into.path)) == ["libonnxruntime.so", "model.onnx"])

        // a file that is not the one written down is refused, and is not left where the detector would open it
        let wrong = dir.appendingPathComponent("wrong", isDirectory: true)
        let badPin = DetectorFiles.Pin(address: base + "/model.onnx", sha256: String(repeating: "0", count: 64), keepAs: "model.onnx")
        switch DetectorFiles.ready(folder: wrong, environment: [:], library: libPin, model: badPin) {
        case .success: Issue.record("a file with the wrong sum was taken")
        case .failure(let f): #expect(f.description.contains("SHA-256"))
        }
        #expect(!fm.fileExists(atPath: wrong.appendingPathComponent("model.onnx").path) && !fm.fileExists(atPath: wrong.appendingPathComponent("model.onnx.part").path))
        // the same for a file out of an archive: the right name, but not the bytes that were written down
        let badLib = DetectorFiles.Pin(address: base + "/pack.nupkg", sha256: sha256Hex(of: spoiled), inside: inside, keepAs: "other.so")
        if case .failure(let f) = DetectorFiles.fetch(badLib, into: wrong, what: "detection library") { #expect(f.description.contains("SHA-256")) } else { Issue.record("a library with the wrong sum was taken") }
        // an address that answers "not found", and one where nothing answers, are said plainly
        let gone = DetectorFiles.Pin(address: base + "/nothing", sha256: sha256Hex(of: model), keepAs: "m2.onnx")
        if case .failure(let f) = DetectorFiles.fetch(gone, into: wrong, what: "detection model") { #expect(f.description.contains("404")) } else { Issue.record("a missing file was taken") }
        let goneZip = DetectorFiles.Pin(address: base + "/nothing", sha256: sha256Hex(of: library), inside: inside, keepAs: "m4.so")
        if case .failure(let f) = DetectorFiles.fetch(goneZip, into: wrong, what: "detection library") { #expect(f.description.contains("404")) } else { Issue.record("a missing archive was taken") }
        let dead = DetectorFiles.Pin(address: "http://127.0.0.1:\(deadLoopbackPort())/x", sha256: sha256Hex(of: model), keepAs: "m3.onnx")
        if case .failure(let f) = DetectorFiles.fetch(dead, into: wrong, what: "detection model", timeout: 10) { #expect(f.description.contains("could not be fetched")) } else { Issue.record("nothing was taken for a file") }
        // an archive without the file wanted in it; a server that will not give parts; a file that is not an archive
        let empty = DetectorFiles.Pin(address: base + "/pack.nupkg", sha256: sha256Hex(of: library), inside: "runtimes/linux-x64/native/libsomethingelse.so", keepAs: "x.so")
        if case .failure(let f) = DetectorFiles.fetch(empty, into: wrong, what: "detection library") { #expect(f.description.contains("not in the archive")) } else { Issue.record("a file that is not there was found") }
        let noParts = DetectorFiles.Pin(address: base + "/whole.nupkg", sha256: sha256Hex(of: library), inside: inside, keepAs: "y.so")
        if case .failure(let f) = DetectorFiles.fetch(noParts, into: wrong, what: "detection library") { #expect(f.description.contains("parts of a file")) } else { Issue.record("an archive was taken whole") }
        let notZip = DetectorFiles.Pin(address: base + "/model.onnx", sha256: sha256Hex(of: library), inside: inside, keepAs: "z.so")
        if case .failure(let f) = DetectorFiles.fetch(notZip, into: wrong, what: "detection library") { #expect(f.description.contains("not a zip archive")) } else { Issue.record("a file that is no archive was unpacked") }
        // all that is in that folder is the library, which was the right file; nothing of the refused ones
        #expect(Set((try? fm.contentsOfDirectory(atPath: wrong.path)) ?? []) == ["libonnxruntime.so"])

        // files named by the person are used as they are and nothing is fetched; a name with no file behind it is said
        let asks = asked.all.count
        let named = try DetectorFiles.ready(folder: wrong, environment: [DetectorFiles.libraryVariable: got.library, DetectorFiles.modelVariable: got.model], library: nil, model: badPin).get()
        #expect(named.library == got.library && named.model == got.model && asked.all.count == asks)
        if case .failure(let f) = DetectorFiles.ready(folder: wrong, environment: [DetectorFiles.libraryVariable: "/nowhere/lib.so"], library: libPin, model: modelPin) { #expect(f.description.contains("CAMDWELL_ORT_LIB")) }
        else { Issue.record("a library that is not there was taken") }
        // with no library written down for this kind of machine, the person is told to name one
        if case .failure(let f) = DetectorFiles.ready(folder: wrong, environment: [:], library: nil, model: modelPin) { #expect(f.description.contains("CAMDWELL_ORT_LIB")) }
        else { Issue.record("a library was found from nowhere") }
        // the library written down for this machine is Microsoft's own package at its lasting address, a sum for each kind
        if let pin = DetectorFiles.library {
            #expect(pin.address == "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/1.31.1/microsoft.ml.onnxruntime.1.31.1.nupkg")
            #expect(pin.sha256.count == 64 && pin.inside?.hasPrefix("runtimes/") == true && pin.inside?.hasSuffix("/native/" + pin.keepAs) == true)
        }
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
        let seen = Recognition.found(things, width: w, height: h)
        let person = try #require(seen.first { $0.label == "person" }, "no person found: \(things)")
        // the man fills the left of the picture from his head down: x about 0.1...0.5, y about 0.17...1
        #expect(person.score > 0.7)
        #expect(person.box[0] < 0.2 && person.box[0] + person.box[2] > 0.4 && person.box[0] + person.box[2] < 0.65, "\(person)")
        #expect(person.box[1] > 0.1 && person.box[1] < 0.3 && person.box[3] > 0.6, "\(person)")
        // the car is across the road on the right: x about 0.78...0.98, y about 0.67...0.78
        let cars = things.filter { $0.kind == 2 }
        #expect(cars.contains { $0.x > 0.7 && $0.y > 0.6 && $0.y + $0.h < 0.85 }, "no car found where the car is: \(things)")
        // looking only at the square around the car, at its own size and not made smaller: the same car, in the same
        // place in the whole picture
        let square = try #require(Recognition.region(moved: [0.78, 0.67, 0.2, 0.11], width: w, height: h))
        #expect(square.side == 320 && square.x + square.side <= w && square.y + square.side <= h)
        let near = try d.look(rgb: raw, width: w, height: h, region: square)
        let car = try #require(cars.first { $0.x > 0.7 && $0.y > 0.6 }), carNear = try #require(near.filter { $0.kind == 2 }.max { Recognition.overlap($0, car) < Recognition.overlap($1, car) }, "no car in the square: \(near)")
        #expect(Recognition.overlap(car, carNear) > 0.6, "\(car) \(carNear)")
        // nothing found in the square lies outside it
        let v = square.shares(width: w, height: h)
        #expect(near.allSatisfy { $0.x >= v[0] - 1e-9 && $0.y >= v[1] - 1e-9 && $0.x + $0.w <= v[0] + v[2] + 1e-9 && $0.y + $0.h <= v[1] + v[3] + 1e-9 })
        #expect(throws: BuiltInDetector.Failure.self) { _ = try d.look(rgb: raw, width: w, height: h, region: .init(x: 400, y: 200, side: 320)) }
        // a plain grey picture has nothing in it, and a picture that is not whole is refused
        #expect(try d.look(rgb: Data(repeating: 128, count: w * h * 3), width: w, height: h).isEmpty)
        #expect(throws: BuiltInDetector.Failure.self) { _ = try d.look(rgb: Data(count: 10), width: w, height: h) }
        // looking again gives the same answer: nothing is left over from the picture before
        #expect(try d.look(rgb: raw, width: w, height: h) == things)
    }

    /// A YOLOX model made for a wide picture (640 x 384), named in CAMDWELL_DETECT_MODEL_WIDE: the detector takes
    /// its size from the model itself, and finds the same things in the same places as YOLOX-Tiny at 416 does.
    @Test("the real detector with a model for a wide picture: the size is the model's own, and the person and the car are where YOLOX-Tiny finds them",
          .enabled(if: env["CAMDWELL_ORT_LIB"] != nil && env["CAMDWELL_DETECT_MODEL"] != nil && env["CAMDWELL_DETECT_MODEL_WIDE"] != nil, "set CAMDWELL_ORT_LIB, CAMDWELL_DETECT_MODEL and CAMDWELL_DETECT_MODEL_WIDE to run it"), .timeLimit(.minutes(3)))
    func realWideDetector() throws {
        let ffmpeg = try #require(Self.ffmpeg, "FFmpeg is needed to open the test picture")
        let library = try #require(Self.env["CAMDWELL_ORT_LIB"]), tinyFile = try #require(Self.env["CAMDWELL_DETECT_MODEL"]), wideFile = try #require(Self.env["CAMDWELL_DETECT_MODEL_WIDE"])
        let tiny = try BuiltInDetector(library: library, model: tinyFile, threads: 1)
        #expect(tiny.shape == Recognition.Shape(416))
        // named the way the server is told of it, and opened: the size comes out of the file
        let files = try DetectorFiles.ready(folder: FileManager.default.temporaryDirectory, environment: [DetectorFiles.libraryVariable: library, DetectorFiles.modelVariable: wideFile]).get()
        let wide = try BuiltInDetector(library: files.library, model: files.model, threads: 1)
        #expect(wide.shape == Recognition.Shape(width: 640, height: 384))
        // a camera's own shape of picture: 640 x 360, the top of the test picture
        let (w, h) = (640, 360)
        let raw = Self.run(ffmpeg, ["-loglevel", "error", "-i", Self.fixtures.appendingPathComponent("person-and-car.jpg").path, "-vf", "scale=640:426,crop=640:360:0:66", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"]).out
        try #require(raw.count == w * h * 3)
        let a = try tiny.look(rgb: raw, width: w, height: h), b = try wide.look(rgb: raw, width: w, height: h)
        for kind in [0, 2] {
            let one = try #require(a.filter { $0.kind == kind }.max { $0.score < $1.score }, "YOLOX-Tiny found no \(kind): \(a)")
            let other = try #require(b.filter { $0.kind == kind }.max { Recognition.overlap($0, one) < Recognition.overlap($1, one) }, "the wide model found no \(kind): \(b)")
            #expect(Recognition.overlap(one, other) > 0.7, "kind \(kind): \(one) \(other)")
            #expect(other.score > 0.5, "\(other)")
        }
        #expect(b.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.x + $0.w <= 1 + 1e-9 && $0.y + $0.h <= 1 + 1e-9 })
        // the square around the car: the same car in the same place in the whole picture
        let car = try #require(b.filter { $0.kind == 2 }.max { $0.score < $1.score })
        let square = try #require(Recognition.region(moved: [car.x, car.y, car.w, car.h], width: w, height: h))
        let near = try wide.look(rgb: raw, width: w, height: h, region: square)
        let carNear = try #require(near.filter { $0.kind == 2 }.max { Recognition.overlap($0, car) < Recognition.overlap($1, car) }, "no car in the square: \(near)")
        #expect(Recognition.overlap(car, carNear) > 0.6, "\(car) \(carNear)")
        let v = square.shares(width: w, height: h)
        #expect(near.allSatisfy { $0.x >= v[0] - 1e-9 && $0.y >= v[1] - 1e-9 && $0.x + $0.w <= v[0] + v[2] + 1e-9 && $0.y + $0.h <= v[1] + v[3] + 1e-9 })
        // grey has nothing in it, and looking again gives the same answer
        #expect(try wide.look(rgb: Data(repeating: 128, count: w * h * 3), width: w, height: h).isEmpty)
        #expect(try wide.look(rgb: raw, width: w, height: h) == b)
        // how long one look takes on one thread, said for whoever runs this: the middle of 30
        func time(_ d: BuiltInDetector) throws -> Double {
            var ms = [Double]()
            for _ in 0..<30 { let t = Date(); _ = try d.look(rgb: raw, width: w, height: h); ms.append(Date().timeIntervalSince(t) * 1000) }
            return ms.sorted()[15]
        }
        print(String(format: "one look, one thread: YOLOX-Tiny 416 %.1f ms, the wide model %.1f ms", try time(tiny), try time(wide)))
    }
}
