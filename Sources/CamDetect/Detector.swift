import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CamKit
import COrt

/// The server's own detector: YOLOX-Tiny run by ONNX Runtime. The arithmetic around it is in CamKit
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

    /// Opens the library and the model. `threads` is how many processor threads one look may use.
    public init(library: String, model: String, threads: Int = 2) throws {
        var why = [CChar](repeating: 0, count: 600)
        guard let s = camort_open(library, model, Int32(threads), &why, Int32(why.count)) else {
            throw Failure(String(cString: why).split(whereSeparator: \.isNewline).joined(separator: " "))
        }
        session = s
        version = String(cString: camort_version(s))
        answer = [Float](repeating: 0, count: Recognition.rows() * 85)
    }

    deinit { camort_close(session) }

    /// Looks at one picture of red, green, blue bytes. Returns every box of a kind Camdwell has a label for that
    /// scores `minScore` or more, the surest first; what counts as seen is decided by `Recognition.seen`.
    public func look(rgb: Data, width: Int, height: Int, minScore: Double = 0.5) throws -> [Recognition.Thing] {
        guard width > 0, height > 0, rgb.count >= width * height * 3 else { throw Failure("The picture is not whole.") }
        let side = Recognition.side
        let input = rgb.withUnsafeBytes { Recognition.input(rgb: $0, width: width, height: height, side: side) }
        var why = [CChar](repeating: 0, count: 600)
        var dims = [Int64](repeating: 0, count: 8), dimCount: Int32 = 0
        let room = answer.count
        let n = input.withUnsafeBufferPointer { i in
            answer.withUnsafeMutableBufferPointer { o in
                camort_run(session, i.baseAddress, Int32(side), Int32(side), o.baseAddress, room, &dims, &dimCount, &why, Int32(why.count))
            }
        }
        guard n >= 0 else { throw Failure(String(cString: why).split(whereSeparator: \.isNewline).joined(separator: " ")) }
        // one picture in, rows of 85 out: anything else is not the model this was written for
        guard n == room, dimCount == 3, dims[1] == Int64(Recognition.rows()), dims[2] == 85 else { throw Failure("The model's answer is not the shape of YOLOX-Tiny at 416.") }
        return Recognition.surest(Recognition.decode(answer, fit: Recognition.fit(width: width, height: height, side: side), minScore: minScore, side: side))
    }
}

/// The two files the detector needs, and how they are had: named by the person (for a machine that is not on the
/// internet, and for tests), or fetched once into a folder and checked against a SHA-256 written down here.
public enum DetectorFiles {
    /// One file to fetch. `inside` set means the address is a .tgz archive and the file wanted is the one in it
    /// whose name begins so (the largest, if several do).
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

    /// ONNX Runtime for this machine, from the project's own releases. nil while no archive is written down for this
    /// kind of machine: the library must then be named by the person.
    ///
    /// None is written down yet. When this was built the project's release pages (github.com/microsoft/onnxruntime)
    /// answered "not found", so no archive could be fetched and no sum taken from a real download; a sum that was
    /// not taken from the real file is worse than none. To add one: Pin(address: the archive for the machine,
    /// sha256: of the archive, inside: "libonnxruntime", keepAs: "libonnxruntime.so" or ".dylib").
    public static let library: Pin? = nil

    public static let libraryVariable = "CAMDWELL_ORT_LIB", modelVariable = "CAMDWELL_DETECT_MODEL"

    /// Where the library and the model are, fetching into `folder` whatever is neither named in `environment` nor
    /// there already. Takes as long as the downloads take; never call it where a camera or a viewer would wait.
    public static func ready(folder: URL, environment: [String: String] = ProcessInfo.processInfo.environment,
                             library: Pin? = DetectorFiles.library, model: Pin = DetectorFiles.model) -> Result<(library: String, model: String), BuiltInDetector.Failure> {
        func one(_ variable: String, _ pin: Pin?, _ what: String) -> Result<String, BuiltInDetector.Failure> {
            if let named = environment[variable], !named.isEmpty {
                return FileManager.default.isReadableFile(atPath: named) ? .success(named) : .failure(.init("\(variable) names a file that is not there: \(named)"))
            }
            guard let pin else { return .failure(.init("The \(what) cannot be fetched for this kind of machine yet. Put it on this machine and name it in \(variable).")) }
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

    /// Fetches one file into `folder` unless it is there already, and checks it. Nothing unchecked is ever left
    /// under the name the detector opens: the download has another name until its sum has been found right.
    private static let oneAtATime = NSLock()
    public static func fetch(_ pin: Pin, into folder: URL, what: String, timeout: Double = 600) -> Result<String, BuiltInDetector.Failure> {
        // one fetch at a time: two at once would share the unfinished file's name
        oneAtATime.lock(); defer { oneAtATime.unlock() }
        let fm = FileManager.default
        let kept = folder.appendingPathComponent(pin.keepAs), mark = folder.appendingPathComponent(pin.keepAs + ".sha256")
        // the mark says which download the kept file came from: a newer build with another sum fetches afresh
        if fm.isReadableFile(atPath: kept.path), (try? String(contentsOf: mark, encoding: .utf8)) == pin.sha256 { return .success(kept.path) }
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return .failure(.init("The folder for the \(what) could not be made: \(folder.path)")) }
        guard let u = URL(string: pin.address) else { return .failure(.init("The address of the \(what) is not an address.")) }
        let part = folder.appendingPathComponent(pin.keepAs + ".part")
        try? fm.removeItem(at: part)
        defer { try? fm.removeItem(at: part) }
        let done = DispatchSemaphore(value: 0)
        final class Said: @unchecked Sendable { var why: String? }       // written once by the download, read after it is over
        let said = Said()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60; c.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: c)
        let task = session.downloadTask(with: u) { file, answer, error in
            defer { done.signal() }
            if let error { said.why = error.localizedDescription; return }
            if let h = answer as? HTTPURLResponse, h.statusCode != 200 { said.why = "the answer was \(h.statusCode)"; return }
            guard let file, (try? fm.moveItem(at: file, to: part)) != nil else { said.why = "the file could not be kept"; return }
        }
        task.resume()
        if done.wait(timeout: .now() + timeout + 5) == .timedOut { session.invalidateAndCancel(); return .failure(.init("The \(what) could not be fetched from \(u.host ?? "its address"): it took too long.")) }
        session.finishTasksAndInvalidate()
        if let problem = said.why { return .failure(.init("The \(what) could not be fetched from \(u.host ?? "its address"): \(problem).")) }
        guard let d = try? Data(contentsOf: part, options: .mappedIfSafe) else { return .failure(.init("The \(what) was fetched and could not be read back.")) }
        guard sha256Hex(of: d) == pin.sha256 else { return .failure(.init("The \(what) that was fetched is not the file that was expected (its SHA-256 is different), so it was not used.")) }
        var from = part
        let room = folder.appendingPathComponent(pin.keepAs + ".unpack")
        try? fm.removeItem(at: room)
        defer { try? fm.removeItem(at: room) }
        if let inside = pin.inside {
            guard (try? fm.createDirectory(at: room, withIntermediateDirectories: true)) != nil, unpack(part, to: room) else { return .failure(.init("The \(what) was fetched and could not be unpacked (tar is needed for that).")) }
            guard let found = largest(named: inside, under: room) else { return .failure(.init("The \(what) was unpacked and the file wanted was not in it.")) }
            from = found
        }
        try? fm.removeItem(at: kept); try? fm.removeItem(at: mark)
        guard (try? fm.moveItem(at: from, to: kept)) != nil, (try? pin.sha256.write(to: mark, atomically: true, encoding: .utf8)) != nil else { return .failure(.init("The \(what) could not be put in \(folder.path).")) }
        return .success(kept.path)
    }

    private static func unpack(_ archive: URL, to folder: URL) -> Bool {
        guard let tar = ["/usr/bin/tar", "/bin/tar"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tar)
        p.arguments = ["-xzf", archive.path, "-C", folder.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 120) { if p.isRunning { p.terminate() } }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// The largest plain file whose name begins with `prefix`: an archive holds the library once and short names
    /// that point at it.
    private static func largest(named prefix: String, under folder: URL) -> URL? {
        var best: (URL, Int)?
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return nil }
        for case let u as URL in walk where u.lastPathComponent.hasPrefix(prefix) {
            guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true, v.isSymbolicLink != true, let n = v.fileSize else { continue }
            if n > (best?.1 ?? -1) { best = (u, n) }
        }
        return best?.0
    }
}
