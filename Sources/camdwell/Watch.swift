import Foundation
import CamKit

// Movement and object detection for the server edition.
//
// The server cannot look at video by itself: decoding H.264/H.265 takes a decoder, and Camdwell carries none.
// It uses FFmpeg when FFmpeg is installed (one small process per camera), and feeds it only the complete pictures
// a camera sends, about one a second. Decoding one picture a second costs very little, so this runs on small
// machines without a graphics card.
//
// Recognising what moved (a person, a car) is optional. It is done by a detection service the user runs
// themselves, on a machine with a graphics card if they want speed (see `ObjectDetector`), or by the server's own
// detector, which is handed the same pictures (see Recognise.swift).

enum FFmpeg {
    /// Where FFmpeg is, if it is installed.
    static let path: String? = ["/usr/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/snap/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }

    /// Turns one complete picture as a camera sent it (H.264 or H.265) into a JPEG of the same size.
    static func jpeg(codec: RTSPClient.Codec, sets: [Data], nals: [Data]) -> Data? {
        guard let path else { return nil }
        var d = Data()
        let sc = Data([0, 0, 0, 1])
        for s in sets { d.append(sc); d.append(s) }
        for n in nals { d.append(sc); d.append(n) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-loglevel", "error", "-f", codec == .h265 ? "hevc" : "h264", "-i", "pipe:0", "-frames:v", "1", "-q:v", "3", "-f", "mjpeg", "pipe:1"]
        let i = Pipe(), o = Pipe()
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        DispatchQueue.global(qos: .utility).async { try? i.fileHandleForWriting.write(contentsOf: d); try? i.fileHandleForWriting.close() }
        // a decoder that sticks is stopped, so that whoever waits for the picture is not kept for ever
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15) { if p.isRunning { p.terminate() } }
        let out = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return out.count > 100 && out.prefix(2) == Data([0xff, 0xd8]) ? out : nil
    }

    /// Turns one raw picture (red, green, blue bytes) into a JPEG.
    static func jpeg(rgb: Data, width: Int, height: Int) -> Data? {
        guard let path else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "\(width)x\(height)", "-i", "pipe:0", "-frames:v", "1", "-q:v", "4", "-f", "mjpeg", "pipe:1"]
        let i = Pipe(), o = Pipe()
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        // write on another thread: a full pipe would otherwise stall both sides
        DispatchQueue.global(qos: .utility).async { try? i.fileHandleForWriting.write(contentsOf: rgb); try? i.fileHandleForWriting.close() }
        // a decoder that sticks is stopped, so that whoever waits for the picture is not kept for ever
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15) { if p.isRunning { p.terminate() } }
        let out = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return out.count > 100 ? out : nil
    }
}

struct DetectionSettings {
    var on: Bool
    var sensitivity: MotionDetector.Sensitivity
    var detector: String            // address of the detection service; empty = movement only
    var minConfidence: Double
}

/// Watches one camera for movement.
final class Watcher {
    private let camera: String
    private let events: EventLog
    private let settings: () -> DetectionSettings
    private let q: DispatchQueue
    private var process: Process?
    private var input: FileHandle?
    private var codec: RTSPClient.Codec?
    private var size = (0, 0)                  // of the pictures FFmpeg hands back
    private var source = (0, 0)
    private var lastFed = 0.0
    private var lastStart = 0.0
    private var gen = 0
    private var motion: MotionDetector?
    private var tracker: EventTracker
    private var detecting = false
    private var lastDetect = 0.0
    private var detections = 0
    private var stopped = false
    // for the settings page: pictures looked at, and the last thing that went wrong
    private var looked = 0
    private var problem = ""

    func report() -> (looked: Int, problem: String) { q.sync { (looked, problem) } }

    /// Told of each picture in which something moved (red, green, blue bytes; width; height; when; and where the
    /// movement was, as shares of the picture: x, y, width, height), for the server's own detector. Must return at once.
    private let moved: ((Data, Int, Int, Double, [Double]) -> Void)?

    init(camera: String, events: EventLog, moved: ((Data, Int, Int, Double, [Double]) -> Void)? = nil, settings: @escaping () -> DetectionSettings) {
        self.camera = camera; self.events = events; self.settings = settings; self.moved = moved
        q = DispatchQueue(label: "watch." + camera, qos: .utility)
        tracker = EventTracker(camera: camera)
    }

    /// Hands over one complete picture as the camera sent it. Called often; most calls return at once.
    func keyframe(codec c: RTSPClient.Codec, sets: [Data], nals: [Data], width: Int, height: Int) {
        let now = Date().timeIntervalSince1970
        q.async { [self] in
            guard !stopped, FFmpeg.path != nil, width > 0, height > 0 else { return }
            guard settings().on else { if process != nil { stopProcess() }; return }      // switched off: no decoder is kept running
            guard now - lastFed >= 0.9 else { return }                  // one picture a second is plenty
            lastFed = now
            if process == nil || !(process?.isRunning ?? false) || codec != c || source != (width, height) {
                // a decoder that keeps dying (a video format this FFmpeg cannot read) is not restarted in a tight loop
                guard now - lastStart >= 15 || codec != c || source != (width, height) else { return }
                lastStart = now
                start(c, width, height)
            }
            guard let input else { return }
            // the picture, with its settings in front and a marker behind so the decoder knows it is complete
            var d = Data()
            let sc = Data([0, 0, 0, 1])
            for s in sets { d.append(sc); d.append(s) }
            for n in nals { d.append(sc); d.append(n) }
            d.append(sc); d.append(c == .h265 ? Data([0x46, 0x01, 0x50]) : Data([0x09, 0xf0]))
            do { try input.write(contentsOf: d) } catch { stopProcess() }
        }
    }

    func stop() {
        q.async { [self] in
            stopped = true
            stopProcess()
            if let e = tracker.finish(at: Date().timeIntervalSince1970) { events.put(e) }
        }
    }

    private func stopProcess() {
        gen += 1
        try? input?.close(); input = nil
        if let p = process, p.isRunning { p.terminate() }
        process = nil
    }

    private func start(_ c: RTSPClient.Codec, _ w: Int, _ h: Int) {
        stopProcess()
        guard let path = FFmpeg.path else { return }
        codec = c; source = (w, h)
        // a picture 640 wide is enough to tell a person from a car, and small enough to handle one a second
        let ow = 640, oh = max(2, Int((Double(h) / Double(w) * 640 / 2).rounded()) * 2)
        size = (ow, oh)
        motion = MotionDetector(width: ow / 4, height: oh / 4, sensitivity: settings().sensitivity)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-loglevel", "error", "-probesize", "32768", "-analyzeduration", "0", "-fflags", "nobuffer", "-flags", "low_delay", "-threads", "1",
                       "-f", c == .h265 ? "hevc" : "h264", "-i", "pipe:0",
                       "-vf", "scale=\(ow):\(oh)", "-pix_fmt", "rgb24", "-f", "rawvideo", "-flush_packets", "1", "pipe:1"]
        let i = Pipe(), o = Pipe()
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { problem = "FFmpeg could not be started."; return }
        process = p; input = i.fileHandleForWriting
        problem = ""
        gen += 1
        let g = gen, need = ow * oh * 3
        let reader = o.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var buf = Data()
            while true {
                let d = reader.availableData
                if d.isEmpty { break }
                buf.append(d)
                while buf.count >= need {
                    // Taken out as fresh copies: on Linux, Data.removeFirst keeps everything ever appended in memory.
                    let copy = buf.subdata(in: buf.startIndex..<buf.startIndex + need)
                    buf = buf.count == need ? Data() : buf.subdata(in: buf.startIndex + need..<buf.endIndex)
                    self?.q.async { if self?.gen == g { self?.picture(copy) } }
                }
            }
        }
    }

    private func picture(_ rgb: Data) {
        guard let motion else { return }
        let s = settings()
        motion.sensitivity = s.sensitivity
        looked += 1
        let (w, h) = size
        // a quarter-size grey copy for the comparison
        let gw = w / 4, gh = h / 4
        var grey = [UInt8](repeating: 0, count: gw * gh)
        rgb.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for y in 0..<gh {
                for x in 0..<gw {
                    let i = ((y * 4 + 1) * w + x * 4 + 1) * 3
                    grey[y * gw + x] = UInt8((Int(p[i]) * 77 + Int(p[i + 1]) * 150 + Int(p[i + 2]) * 29) >> 8)
                }
            }
        }
        let reading = grey.withUnsafeBufferPointer { motion.feed($0) }
        let now = Date().timeIntervalSince1970
        if reading.moving, let b = reading.box { moved?(rgb, w, h, now, [b.0, b.1, b.2, b.3]) }
        switch tracker.feed(reading, at: now) {
        case .began(var e):
            detections = 0
            if let j = FFmpeg.jpeg(rgb: rgb, width: w, height: h), events.picture(e.id, j) { e.hasPicture = true; recognise(e.id, j, s) }
            keep(e)
        case .grew(let e):
            keep(e)
            // a clearer look as the thing moves further into view, a few times at most
            if !s.detector.isEmpty, detections < 4, now - lastDetect > 2.5, let j = FFmpeg.jpeg(rgb: rgb, width: w, height: h) { recognise(e.id, j, s) }
        case .ended(let e): keep(e)
        case .none: break
        }
    }

    /// Saves an event without losing what has been learned about it meanwhile (its picture, what was recognised).
    private func keep(_ e: CamEvent) { events.merge(e) }

    private func recognise(_ id: String, _ jpeg: Data, _ s: DetectionSettings) {
        guard !s.detector.isEmpty, !detecting else { return }
        detecting = true; detections += 1; lastDetect = Date().timeIntervalSince1970
        DispatchQueue.global(qos: .utility).async { [self] in
            let outcome = ObjectDetector.detect(address: s.detector, jpeg: jpeg, minConfidence: s.minConfidence)
            q.async { [self] in
                detecting = false
                switch outcome {
                case .failed(let why): problem = why
                case .ok(let found):
                    problem = ""
                    guard !found.isEmpty else { return }
                    events.update(id) { e in for f in found { e.labels[f.label] = max(e.labels[f.label] ?? 0, f.confidence) }; e.source = CamEvent.outside }
                }
            }
        }
    }
}
