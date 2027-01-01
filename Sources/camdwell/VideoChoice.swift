import Foundation
import CamKit

enum VideoChoice: String {
    case h264, h265, mjpeg

    private static let slots = DispatchSemaphore(value: 2)
    // someone who only watches may hold one of the two, so the owner always has one
    private static let viewerSlot = DispatchSemaphore(value: 1)

    /// When the last video came out of FFmpeg, and whether it was stopped for being silent or for running too long.
    private final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var last = Date(), sending = false, done = false
        func waiting() { lock.lock(); last = Date(); sending = false; lock.unlock() }
        func busy() { lock.lock(); sending = true; lock.unlock() }
        func finish() { lock.lock(); done = true; lock.unlock() }
        var finished: Bool { lock.lock(); defer { lock.unlock() }; return done }
        func silent(_ seconds: Double) -> Bool { lock.lock(); defer { lock.unlock() }; return !sending && Date().timeIntervalSince(last) > seconds }
    }

    private static func take(_ viewer: Bool) -> Bool {
        // a moment's patience: whoever changes camera or format lets go of the conversion before only now
        let until = DispatchTime.now() + 3
        if viewer, viewerSlot.wait(timeout: until) != .success { return false }
        if slots.wait(timeout: until) == .success { return true }
        if viewer { viewerSlot.signal() }
        return false
    }
    private static func give(_ viewer: Bool) { slots.signal(); if viewer { viewerSlot.signal() } }
    private static let full = "The server is already converting as many videos as it can. Try Original, or try again shortly."

    private static func busy(_ viewer: Bool) -> String {
        viewer ? "Watch-only accounts share one conversion, and it is in use. Choose Original under Live format, or try again shortly." : full
    }
    /// FFmpeg waiting for video does not listen to a polite request to stop.
    private static func stop(_ p: Process) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }

    /// Says why a conversion could not start now, or nil: a page asks this before it hands the address to the browser to save.
    static func refusal(_ r: Server.Request) -> String? {
        guard FFmpeg.path != nil else { return "FFmpeg is required for conversion." }
        guard take(r.viewer) else { return busy(r.viewer) }
        give(r.viewer); return nil
    }

    // Remux the original recording unchanged unless conversion was explicitly requested.
    // Input comes only from Camdwell, never from a client-supplied FFmpeg argument.
    func convert(_ server: Server, _ r: Server.Request, download: String? = nil, seconds: Int? = nil,
                 input: @escaping (@escaping (Data) -> Bool) -> Void) {
        guard let path = FFmpeg.path else { server.fail(r,"503 Service Unavailable","FFmpeg is required for conversion."); return }
        guard Self.take(r.viewer) else { server.fail(r,"503 Service Unavailable",Self.busy(r.viewer)); return }
        defer { Self.give(r.viewer) }
        let p = Process(), source = Pipe(), destination = Pipe()
        let live = download == nil, jpeg = self == .mjpeg
        let ext = jpeg ? "mov" : "mp4"
        var args = ["-nostdin","-loglevel","error","-protocol_whitelist","pipe","-threads","1","-probesize","32768","-analyzeduration","0","-f","mov","-i","pipe:0","-map","0:v:0"]
        if let seconds { args += ["-t",String(seconds)] }
        if live || seconds != nil { args += ["-an"] }
        else { args += ["-map","0:a:0?","-c:a","aac","-b:a","96k"] }
        args += ["-threads","2","-vf","scale=trunc(iw/2)*2:trunc(ih/2)*2"]
        switch self {
        case .h264: args += ["-c:v","libx264","-pix_fmt","yuv420p","-preset","veryfast","-tune","zerolatency","-profile:v","main","-g","24"]
        case .h265: args += ["-c:v","libx265","-pix_fmt","yuv420p","-preset","ultrafast","-tune","zerolatency","-tag:v","hvc1","-x265-params","pools=1:frame-threads=1:log-level=error","-g","24"]
        case .mjpeg: args += ["-c:v","mjpeg","-pix_fmt","yuvj420p","-q:v","5"]
        }
        if jpeg && live { args += ["-f","mpjpeg","-boundary_tag","camdwell"] }
        else { args += ["-movflags","empty_moov+default_base_moof+frag_keyframe","-frag_duration","500000","-f",ext] }
        p.arguments = args + ["-flush_packets","1","pipe:1"]
        p.executableURL = URL(fileURLWithPath:path)
        p.standardInput = source; p.standardOutput = destination; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { server.fail(r,"503 Service Unavailable","Unable to start FFmpeg."); return }
        let writer = source.fileHandleForWriting, reader = destination.fileHandleForReading
        Thread.detachNewThread {
            defer { try? writer.close() }
            input { part in
                guard p.isRunning else { return false }
                do { try writer.write(contentsOf:part); return true } catch { return false }
            }
        }
        defer {
            try? reader.close()
            Self.stop(p)
            p.waitUntilExit()
        }
        // A saved clip may take up to six hours while video keeps coming out. Live conversion ends after an hour and
        // a ten-second recording after a minute; any of them ends when nothing has come out for a minute.
        let progress = Progress(), ends = seconds != nil ? Date().addingTimeInterval(60) : live ? Date().addingTimeInterval(3600) : Date().addingTimeInterval(21_600)
        defer { progress.finish() }
        Thread.detachNewThread {
            while !progress.finished {
                if Date() > ends || progress.silent(60) { Self.stop(p); return }
                usleep(500_000)
            }
        }
        let type = jpeg ? (live ? "multipart/x-mixed-replace; boundary=camdwell" : "video/quicktime") : "video/mp4"
        var header = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
        // a file to keep is sent in counted pieces, so a browser can tell one that was cut short from a whole one
        let counted = download != nil
        if counted { header += "Transfer-Encoding: chunked\r\n" }
        if let download { header += "Content-Disposition: attachment; filename=\"\(download)-\(rawValue).\(ext)\"\r\n" }
        else if !jpeg {
            let codec = self == .h264 ? "avc1.4D4028" : "hvc1.1.6.L120.B0"
            header += "X-Mime: video/mp4; codecs=\"\(codec)\"\r\n"
        }
        var started = false
        while true {
            progress.waiting()
            let d = reader.availableData
            if d.isEmpty { break }
            progress.busy()
            if !started {
                guard tcpWrite(r.fd, Data((header+"\r\n").utf8)) else { return }
                started = true
            }
            if !tcpWrite(r.fd, counted ? Data("\(String(d.count, radix: 16))\r\n".utf8) + d + Data("\r\n".utf8) : d) { return }
        }
        if started, counted {
            p.waitUntilExit()
            if p.terminationReason == .exit, p.terminationStatus == 0 { _ = tcpWrite(r.fd, Data("0\r\n\r\n".utf8)) }
        }
        if !started { server.fail(r,"503 Service Unavailable","Conversion failed. Choose Original or check the encoder.") }
    }
}
