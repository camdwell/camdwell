import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CamKit

// Multipart JPEG cameras are normalised to H.264 once per recorder feed.
// Keep camera credentials out of process arguments. No redirects or cookie storage.
final class MotionJPEGInput: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let process = Process(), input = Pipe(), output = Pipe()
    private let queue: DispatchQueue
    private let client: RTSPClient
    private var session: URLSession?
    private var stopped = false
    private var sps: Data?, pps: Data?, lastSets = [Data]()
    private var frame = [Data](), key = false, count = 0
    private var tick: UInt32 = 0

    init(_ client: RTSPClient, queue: DispatchQueue) {
        self.client = client; self.queue = queue
    }

    func start(_ url: URL, _ cam: Camera) {
        guard let path = FFmpeg.path else { client.onClose?("MJPEG requires FFmpeg"); return }
        process.executableURL = URL(fileURLWithPath:path)
        process.arguments = ["-nostdin","-loglevel","error","-protocol_whitelist","pipe","-f","mjpeg","-probesize","32768","-analyzeduration","0","-threads","1","-use_wallclock_as_timestamps","1",
            "-i","pipe:0","-an","-vf","fps=10,scale=trunc(iw/2)*2:trunc(ih/2)*2","-c:v","libx264","-threads","2",
            "-pix_fmt","yuv420p","-preset","veryfast","-tune","zerolatency","-g","10",
            "-x264-params","aud=1:repeat-headers=1","-f","h264","pipe:1"]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { client.onClose?("MJPEG decoder unavailable"); return }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil; cfg.urlCredentialStorage = nil; cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 20
        let session = URLSession(configuration:cfg,delegate:self,delegateQueue:nil)
        self.session = session
        var request = URLRequest(url:url)
        if !cam.user.isEmpty {
            let login = Data((cam.user+":"+cam.password).utf8).base64EncodedString()
            request.setValue("Basic "+login,forHTTPHeaderField:"Authorization")
        }
        session.dataTask(with:request).resume()
        let reader = output.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var bytes = Data()
            let marker = Data([0,0,1])
            while true {
                let d = reader.availableData
                guard !d.isEmpty, bytes.count + d.count <= 8_000_000 else { break }
                let offset = max(3,bytes.count-2)
                bytes.append(d)
                var from = offset
                while from < bytes.count, let next = bytes.range(of:marker,in:from..<bytes.count) {
                    var end = next.lowerBound
                    if end > 0 && bytes[end-1] == 0 { end -= 1 }
                    let start = bytes.starts(with:marker) ? 3 : 4
                    if end > start {
                        let n = bytes.subdata(in:start..<end)
                        self?.queue.sync { self?.nal(n) }
                    }
                    bytes = bytes.subdata(in:next.lowerBound..<bytes.count)
                    from = 3
                }
            }
            self?.queue.async { [weak self] in self?.finish("MJPEG stream ended") }
        }
    }

    private func nal(_ n: Data) {
        guard !stopped, let byte = n.first else { return }
        switch byte & 31 {
        case 7: sps = n
        case 8: pps = n
        case 9:
            if let sps, let pps, !frame.isEmpty {
                let sets = [sps,pps]
                if sets != lastSets { client.onParams?(.h264,sets); lastSets = sets }
                client.onFrame?(frame,key,tick); tick &+= 9000
            }
            frame = []; key = false; count = 0
        case 1,5:
            count += n.count
            guard count <= 8_000_000, frame.count < 512 else { finish("MJPEG picture too large"); return }
            key = key || (byte & 31 == 5)
            frame.append(n)
        default: break
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        // Foundation on Apple platforms may deliver each multipart image as an individual response.
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        let ok = status == 200 && ["multipart/x-mixed-replace","image/jpeg"].contains(response.mimeType?.lowercased() ?? "")
        completionHandler(ok ? .allow : .cancel)
        if !ok { queue.async { self.finish("Check the MJPEG address and login") } }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Linux hands over data without waiting for what it gave before: a camera faster than the converter is let go.
        guard session.delegateQueue.operationCount < 256 else {
            dataTask.cancel()
            queue.async { self.finish("The camera sends MJPEG faster than this server can convert it") }
            return
        }
        do { try input.fileHandleForWriting.write(contentsOf:data) }
        catch { dataTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? input.fileHandleForWriting.close()
    }
    private func finish(_ why:String) {
        guard !stopped else { return }
        stop()
        client.onClose?(why)
    }
    func stop() {
        stopped = true
        session?.invalidateAndCancel(); session = nil
        if process.isRunning { process.terminate() }
    }
}
