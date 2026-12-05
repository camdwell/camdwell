import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CamKit
import COrt

/// The server's own detector: a YOLOX model (YOLOX-Tiny unless another is named) run by ONNX Runtime. The arithmetic around it is in CamKit
/// (Recognition.swift); this is the part that needs the library and the model file.
///
/// Not safe to use from two threads at once: the server gives it one queue of its own.
public final class BuiltInDetector {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        public init(_ why: String) { description = why }
    }

    private let session: OpaquePointer
    private var answer: [Float]
    /// The version the library says it is.
    public let version: String
    /// The size of the picture the model takes: what the model itself says, or a square of 416 when it does not.
    public let shape: Recognition.Shape

    /// Opens the library and the model. `threads` is how many processor threads one look may use.
    public init(library: String, model: String, threads: Int = 2) throws {
        var why = [CChar](repeating: 0, count: 600)
        guard let s = camort_open(library, model, Int32(threads), &why, Int32(why.count)) else {
            throw Failure(String(cString: why).split(whereSeparator: \.isNewline).joined(separator: " "))
        }
        session = s
        version = String(cString: camort_version(s))
        var h: Int32 = 0, w: Int32 = 0
        var said = Recognition.Shape(Recognition.side)
        let says = camort_input_size(s, &h, &w)
        guard says >= 0 else { camort_close(s); throw Failure("The model does not take a colour picture the way a YOLOX model does.") }
        if says == 1 {
            said = Recognition.Shape(width: Int(w), height: Int(h))
            guard said.usable else { camort_close(s); throw Failure("The model takes pictures of \(w) x \(h), which is not a size a YOLOX model has.") }
        }
        shape = said
        answer = [Float](repeating: 0, count: Recognition.rows(shape: said) * 85)
    }

    deinit { camort_close(session) }

    /// Looks at one picture of red, green, blue bytes, or at one square part of it (`region`). Returns every box of
    /// a kind Camdwell has a label for that scores `minScore` or more, the surest first, placed as shares of the
    /// whole picture; what counts is decided by `Recognition.found` and `ThingsSeen`.
    public func look(rgb: Data, width: Int, height: Int, region: Recognition.Region? = nil, minScore: Double = 0.35) throws -> [Recognition.Thing] {
        guard width > 0, height > 0, rgb.count >= width * height * 3 else { throw Failure("The picture is not whole.") }
        if let r = region { guard r.side > 0, r.x >= 0, r.y >= 0, r.x + r.side <= width, r.y + r.side <= height else { throw Failure("The part of the picture to look at is not inside it.") } }
        let shape = shape
        let input = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: width, height: height, region: region, shape: shape) }
        var why = [CChar](repeating: 0, count: 600)
        var dims = [Int64](repeating: 0, count: 8), dimCount: Int32 = 0
        let room = answer.count
        let n = input.withUnsafeBufferPointer { i in
            answer.withUnsafeMutableBufferPointer { o in
                camort_run(session, i.baseAddress, Int32(shape.height), Int32(shape.width), o.baseAddress, room, &dims, &dimCount, &why, Int32(why.count))
            }
        }
        guard n >= 0 else { throw Failure(String(cString: why).split(whereSeparator: \.isNewline).joined(separator: " ")) }
        // one picture in, rows of 85 out: anything else is not the model this was written for
        guard n == room, dimCount == 3, dims[1] == Int64(Recognition.rows(shape: shape)), dims[2] == 85 else { throw Failure("The model's answer is not the shape of a YOLOX model at \(shape.width) x \(shape.height).") }
        guard let r = region else { return Recognition.surest(Recognition.decode(answer, fit: Recognition.fit(width: width, height: height, shape: shape), minScore: minScore, shape: shape)) }
        // the square was fitted into the detector's view like any picture: its boxes are shares of the square, and are put back in the picture
        return Recognition.surest(Recognition.decode(answer, fit: Recognition.fit(width: r.side, height: r.side, shape: shape), minScore: minScore, shape: shape)).map { Recognition.whole($0, from: r, width: width, height: height) }
    }
}

/// The two files the detector needs, and how they are had: named by the person (for a machine that is not on the
/// internet, and for tests), or fetched once into a folder and checked against a SHA-256 written down here.
public enum DetectorFiles {
    /// One file to fetch, known by the SHA-256 of the file itself as it is kept. `inside` set means the address is
    /// a zip archive and the file wanted is the one in it with exactly that name: only that file's bytes are
    /// fetched, not the archive (see `Zip` in CamKit).
    public struct Pin {
        public let address: String
        public let sha256: String
        public let inside: String?
        public let keepAs: String
        public init(address: String, sha256: String, inside: String? = nil, keepAs: String) {
            self.address = address; self.sha256 = sha256; self.inside = inside; self.keepAs = keepAs
        }
    }

    /// YOLOX-Tiny, 416 x 416, from the YOLOX project's own release (Apache-2.0).
    public static let model = Pin(address: "https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.onnx",
                                  sha256: "427cc366d34e27ff7a03e2899b5e3671425c262ea2291f88bb942bc1cc70b0f7", keepAs: "yolox_tiny.onnx")

    /// YOLOX-S for a wide picture, 640 x 384: the YOLOX project's own yolox_s weights (Apache-2.0) put through its own
    /// export at that size, and kept among Camdwell's releases because the project publishes the square one only.
    /// Twice the work of YOLOX-Tiny for each look; finds small and parked things Tiny misses.
    public static let wideModel = Pin(address: "https://github.com/camdwell/camdwell/releases/download/models-1/yolox_s_640x384.onnx",
                                      sha256: "5e3fc459ac51a6e97f2dd12bd3eb1d3519f05a05ff0560f39b016deaa6f61a48", keepAs: "yolox_s_640x384.onnx")

    /// The models that can be asked for by name in `CAMDWELL_DETECT_MODEL` in place of a file's path.
    public static let byName: [String: Pin] = ["yolox-tiny": model, "yolox-s": wideModel]

    /// ONNX Runtime (MIT), version 1.31.1 of 28 October 2026, out of Microsoft's own NuGet package
    /// Microsoft.ML.OnnxRuntime: a zip archive at an address that never changes, holding the library for each kind
    /// of machine. The sums are of the library files themselves, taken from that package on 5 December 2026.
    /// nil for a kind of machine the package has no library for: the library must then be named by the person.
    public static let libraryVersion = "1.31.1"
    public static let libraryPackage = "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/\(libraryVersion)/microsoft.ml.onnxruntime.\(libraryVersion).nupkg"
    public static let library: Pin? = {
        #if os(Linux) && arch(x86_64)
        return Pin(address: libraryPackage, sha256: "a96f132e5eb5ca04e23a7d2fc1078fb95aa591e8d71d0f237702ece3a1e0f4ea", inside: "runtimes/linux-x64/native/libonnxruntime.so", keepAs: "libonnxruntime.so")
        #elseif os(Linux) && arch(arm64)
        return Pin(address: libraryPackage, sha256: "7e17c55d675be73f67a218dbecb55522395f61dafb3da03ebc7ade56a4c2f813", inside: "runtimes/linux-arm64/native/libonnxruntime.so", keepAs: "libonnxruntime.so")
        #elseif os(macOS) && arch(arm64)
        return Pin(address: libraryPackage, sha256: "2685dc296147c47b0dbd8e0615547b12fc0c445d158d1f374cbd0705d9626fdc", inside: "runtimes/osx-arm64/native/libonnxruntime.dylib", keepAs: "libonnxruntime.dylib")
        #else
        return nil
        #endif
    }()

    public static let libraryVariable = "CAMDWELL_ORT_LIB", modelVariable = "CAMDWELL_DETECT_MODEL"

    /// Where the library and the model are, fetching into `folder` whatever is neither named in `environment` nor
    /// there already. Takes as long as the downloads take; never call it where a camera or a viewer would wait.
    public static func ready(folder: URL, environment: [String: String] = ProcessInfo.processInfo.environment,
                             library: Pin? = DetectorFiles.library, model: Pin = DetectorFiles.model) -> Result<(library: String, model: String), BuiltInDetector.Failure> {
        // a model asked for by name is fetched and checked like the usual one; anything else there is a file's path
        var environment = environment, model = model
        if let asked = environment[modelVariable]?.trimmingCharacters(in: .whitespaces).lowercased(), let pin = byName[asked] {
            model = pin; environment[modelVariable] = nil
        }
        func one(_ variable: String, _ pin: Pin?, _ what: String) -> Result<String, BuiltInDetector.Failure> {
            if let named = environment[variable], !named.isEmpty {
                return FileManager.default.isReadableFile(atPath: named) ? .success(named) : .failure(.init("\(variable) names a file that is not there: \(named)"))
            }
            guard let pin else { return .failure(.init("The \(what) cannot be fetched for this kind of machine. Put it on this machine and name it in \(variable).")) }
            return fetch(pin, into: folder, what: what)
        }
        switch one(libraryVariable, library, "detection library (ONNX Runtime)") {
        case .failure(let f): return .failure(f)
        case .success(let lib):
            switch one(modelVariable, model, "detection model") {
            case .failure(let f): return .failure(f)
            case .success(let m): return .success((lib, m))
            }
        }
    }

    private static let oneAtATime = NSLock()
    /// The kept files whose sums have been worked out and found right since this program started.
    private static var checked = Set<String>()

    /// For tests: makes the next `fetch` work out a kept file's sum again, as a new start of the server does.
    public static func forgetChecks() { oneAtATime.lock(); checked = []; oneAtATime.unlock() }

    /// Fetches one file into `folder` unless it is there already, and checks it. Nothing unchecked is ever left
    /// under the name the detector opens: what is fetched is held in memory until its sum has been found right.
    /// A file kept from before is believed only once its own sum has been worked out again, the first time it is
    /// asked for after each start; one that has changed is fetched afresh.
    public static func fetch(_ pin: Pin, into folder: URL, what: String, timeout: Double = 600) -> Result<String, BuiltInDetector.Failure> {
        // one fetch at a time: two at once would write the same file
        oneAtATime.lock(); defer { oneAtATime.unlock() }
        let fm = FileManager.default
        let kept = folder.appendingPathComponent(pin.keepAs), key = kept.path + "\n" + pin.sha256
        try? fm.removeItem(at: folder.appendingPathComponent(pin.keepAs + ".sha256"))        // a mark earlier versions left; the file's own sum is what counts
        if fm.isReadableFile(atPath: kept.path) {
            if checked.contains(key) { return .success(kept.path) }
            if let d = try? Data(contentsOf: kept, options: .mappedIfSafe), sha256Hex(of: d) == pin.sha256 { checked.insert(key); return .success(kept.path) }
            try? fm.removeItem(at: kept)                 // not the file that is meant (an older version, or damaged)
        }
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return .failure(.init("The folder for the \(what) could not be made: \(folder.path)")) }
        guard let u = URL(string: pin.address) else { return .failure(.init("The address of the \(what) is not an address.")) }
        let host = u.host ?? "its address"
        let session = web
        let until = Date().addingTimeInterval(timeout)
        let got: Data
        if let inside = pin.inside {
            // only the end of the archive, its list, and the one file's bytes are asked for
            var said: String?
            switch part(session, u, "bytes=-\(Zip.tailLength)", most: Zip.tailLength, until) {
            case .failure(let why): return .failure(.init("The \(what) could not be fetched from \(host): \(why)."))
            case .success(let tail):
                guard let total = tail.total else { return .failure(.init("The \(what) could not be fetched from \(host): the address does not give out parts of a file.")) }
                let file = Zip.file(named: inside, tail: [UInt8](tail.data), total: total, most: mostUnpacked) { from, count in
                    guard count > 0, count <= max(mostUnpacked, 64 << 20) else { return count == 0 ? [] : nil }
                    switch part(session, u, "bytes=\(from)-\(from + count - 1)", most: count, until) {
                    case .failure(let why): said = why.description; return nil
                    case .success(let p): return p.data.count == count ? [UInt8](p.data) : nil
                    }
                }
                switch file {
                case .failure(let p): return .failure(.init("The \(what) could not be fetched from \(host): \(said ?? p.description)."))
                case .success(let bytes): got = Data(bytes)
                }
            }
        } else {
            switch part(session, u, nil, most: mostWhole, until) {
            case .failure(let why): return .failure(.init("The \(what) could not be fetched from \(host): \(why)."))
            case .success(let whole): got = whole.data
            }
        }
        guard sha256Hex(of: got) == pin.sha256 else { return .failure(.init("The \(what) that was fetched is not the file that was expected (its SHA-256 is different), so it was not used.")) }
        // written whole under another name first, so that the name the detector opens never holds half a file
        let unfinished = folder.appendingPathComponent(pin.keepAs + ".part")
        try? fm.removeItem(at: unfinished)
        defer { try? fm.removeItem(at: unfinished) }
        guard (try? got.write(to: unfinished)) != nil, (try? fm.moveItem(at: unfinished, to: kept)) != nil else { return .failure(.init("The \(what) could not be put in \(folder.path).")) }
        checked.insert(key)
        return .success(kept.path)
    }

    /// One connection to the web for all the fetching, kept for as long as the server runs: on Linux, closing one
    /// down just as its last answer arrives can stop the whole program.
    private static let fetching = Fetching()
    private static let web: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60; c.timeoutIntervalForResource = 3600
        return URLSession(configuration: c, delegate: fetching, delegateQueue: nil)
    }()

    /// The largest whole file that is taken (the model is 20 MB) and the largest file unpacked out of an archive.
    static let mostWhole = 128 << 20, mostUnpacked = 64 << 20

    /// Takes the answers in as they come, so that one that is not what was asked for is stopped at its first
    /// line, and one that is longer than it may be is stopped there: nothing an address sends is held in memory
    /// beyond `most` bytes.
    private final class Fetching: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        final class Job: @unchecked Sendable {
            let most: Int, part: Bool
            var data = Data(), total: Int?, why: String?        // touched by the answers' own queue until `finish`
            private let done = DispatchSemaphore(value: 0), lock = NSLock()
            private var over = false
            init(most: Int, part: Bool) { self.most = most; self.part = part }
            func finish() { lock.lock(); let first = !over; over = true; lock.unlock(); if first { done.signal() } }
            func wait(_ seconds: Double) -> Bool { done.wait(timeout: .now() + seconds) == .success }
        }
        private let lock = NSLock()
        private var jobs = [Int: Job]()
        func add(_ id: Int, _ j: Job) { lock.lock(); jobs[id] = j; lock.unlock() }
        func drop(_ id: Int) { lock.lock(); jobs[id] = nil; lock.unlock() }
        private func job(_ id: Int) -> Job? { lock.lock(); defer { lock.unlock() }; return jobs[id] }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let j = job(dataTask.taskIdentifier), j.why == nil else { completionHandler(.cancel); return }
            func no(_ why: String) { j.why = why; completionHandler(.cancel); j.finish() }
            guard let h = response as? HTTPURLResponse else { return no("there was no answer") }
            if j.part {
                // 206 is "here is the part you asked for"; 200 would be the whole file, which was not asked for
                guard h.statusCode == 206 else { return no(h.statusCode == 200 ? "the address does not give out parts of a file" : "the answer was \(h.statusCode)") }
                // "bytes 100-199/5000": the figure after the stroke is the length of the whole file
                j.total = (h.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            } else {
                guard h.statusCode == 200 else { return no("the answer was \(h.statusCode)") }
            }
            guard response.expectedContentLength <= Int64(j.most) else { return no("the answer is longer than it can be") }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard let j = job(dataTask.taskIdentifier), j.why == nil else { return }
            guard data.count <= j.most - j.data.count else { j.why = "the answer is longer than it can be"; dataTask.cancel(); j.finish(); return }
            j.data.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let j = job(task.taskIdentifier) else { return }
            drop(task.taskIdentifier)
            if j.why == nil, let error { j.why = error.localizedDescription }
            j.finish()
        }
    }

    /// One answer from an address: the whole file (`range` nil), or the part of it asked for, with the length of
    /// the whole file when the answer says it, and never more than `most` bytes. Waits for it; the reason is given
    /// in a few plain words otherwise.
    private static func part(_ session: URLSession, _ u: URL, _ range: String?, most: Int, _ until: Date) -> Result<(data: Data, total: Int?), BuiltInDetector.Failure> {
        let left = until.timeIntervalSinceNow
        guard left > 0 else { return .failure(.init("it took too long")) }
        var r = URLRequest(url: u)
        if let range { r.setValue(range, forHTTPHeaderField: "Range") }
        let job = Fetching.Job(most: most, part: range != nil)
        let task = session.dataTask(with: r)
        fetching.add(task.taskIdentifier, job)
        task.resume()
        guard job.wait(left + 5) else { fetching.drop(task.taskIdentifier); task.cancel(); return .failure(.init("it took too long")) }
        if let why = job.why { return .failure(.init(why)) }
        return .success((job.data, range == nil ? job.data.count : job.total))
    }
}
