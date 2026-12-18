import Foundation
import CamKit

/// Reads a run of MP4 boxes as they arrive. Camdwell's server sends one picture (or one packet of sound) per piece.
private struct Boxes {
    var buf = [UInt8]()
    /// Complete boxes received so far, in order; `false` when what arrived is not MP4.
    mutating func take(_ d: Data, _ each: (String, ArraySlice<UInt8>) -> Void) -> Bool {
        buf.append(contentsOf: d)
        var off = 0
        while buf.count - off >= 8 {
            let size = Int(buf[off]) << 24 | Int(buf[off + 1]) << 16 | Int(buf[off + 2]) << 8 | Int(buf[off + 3])
            guard size >= 8, size < 64_000_000 else { return false }
            if buf.count - off < size { break }
            each(String(decoding: buf[(off + 4)..<(off + 8)], as: UTF8.self), buf[(off + 8)..<(off + size)])
            off += size
        }
        if off > 0 { buf.removeFirst(off) }
        return true
    }
    /// Part of a box has arrived and the rest has not.
    var partial: Bool { !buf.isEmpty }
    static func find(_ tag: String, in b: ArraySlice<UInt8>) -> Int? {
        let t = Array(tag.utf8)
        guard b.count >= 4 else { return nil }
        var i = b.startIndex
        while i + 4 <= b.endIndex {
            if b[i] == t[0], b[i + 1] == t[1], b[i + 2] == t[2], b[i + 3] == t[3] { return i + 4 }
            i += 1
        }
        return nil
    }
}

/// One camera's picture from a Camdwell server, over the web address. Offers the same calls as the straight-from-camera
/// client, so the player does not care which it has.
final class ServerStream: NSObject, URLSessionDataDelegate {
    var onParams: ((RTSPClient.Codec, [Data]) -> Void)?
    var onAU: (([Data], Bool) -> Void)?
    var onClose: ((String) -> Void)?
    /// Which stream the server says this is: "hd" or "sd".
    var onQuality: ((String) -> Void)?
    private(set) var loginRefused = false
    /// For recorded footage: the moment the first picture was recorded (seconds since 1970), as the server said it.
    private(set) var startTime: Double?

    private let url: URL
    private let q: DispatchQueue
    private var session: URLSession?
    private var boxes = Boxes()
    private var codec = RTSPClient.Codec.h264
    private var closed = false
    /// What the server answered (200 when it sent the stream); 0 when it was never reached.
    private(set) var status = 0
    private var problem = Data()
    private var retried = false
    /// For recorded footage, in place of `onAU`: each picture with the moment it was recorded (seconds since 1970),
    /// when the server said when the first one was. Called on the queue.
    var onPicture: (([Data], Bool, Double?) -> Void)?
    /// Recorded footage is wanted from this moment exactly (seconds since 1970). The server can only begin at the
    /// complete picture before it: the pictures from there up to this moment are handed to `onLeadIn` at once, to be
    /// decoded without being shown, and the pace of the footage starts at the first picture shown. Set before `start`.
    var showFrom: Double?
    /// The third value is the moment the picture was recorded.
    var onLeadIn: (([Data], Bool, Double) -> Void)?
    private var ledIn = false
    /// Recorded video arrives up to a second early and is shown at its own pace; live video is shown as it comes.
    private let paced: Bool
    /// Recorded video is handed over the moment it arrives (see `init`).
    private let unpaced: Bool
    /// How fast recorded video is shown: the speed the address asks the server for.
    private let rate: Double
    private var began = 0.0
    private var media = 0.0
    /// How far into the stretch the pace is counted from (see `showFrom`).
    private var paceFrom = 0.0
    private var duration = 3600.0
    /// Recorded pictures waiting for their moment to be shown (one handed over at once is not counted).
    private var waiting = 0
    /// Why the stream ended, kept while its last pictures still wait their turn and said once they have been shown.
    private var endWhy: String?
    /// The link is known to have failed: the connection gave an error (nothing came for too long, say, or the
    /// server was not reached), or the last piece came only in part. (Not every failure shows: a link that is reset,
    /// or a server shut down while it sends, looks the same from here as a stream that has ended. So a recording
    /// that stops is asked for once more by the player.)
    private(set) var cutOff = false

    /// `unpaced`: recorded pictures are wanted as fast as they come, not at the pace they were recorded (a step to one
    /// picture reads a stretch of the recording without showing it).
    init(url: URL, queue: DispatchQueue, unpaced: Bool = false) {
        self.url = url; q = queue
        paced = url.path.hasPrefix("/play/")
        self.unpaced = unpaced
        rate = PlaybackSpeed.rate(of: url)
    }

    func start() { q.async { self.open() } }

    /// Called on the player's queue.
    func stop() { closed = true; session?.invalidateAndCancel(); session = nil }

    private func open() {
        guard !closed else { return }
        let oq = OperationQueue(); oq.underlyingQueue = q; oq.maxConcurrentOperationCount = 1
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        boxes = Boxes(); status = 0; problem = Data()
        let s = URLSession(configuration: c, delegate: self, delegateQueue: oq)
        session = s
        s.dataTask(with: ServerLink.shared.request(url)).resume()
    }

    private func fail(_ why: String) {
        guard !closed else { return }
        closed = true
        session?.invalidateAndCancel(); session = nil
        onClose?(why)
    }

    /// Said on every tile of a server whose password it refused (one refusal is remembered for all of them).
    static let refusedNote = "The server refused the saved password. Open Settings, Camdwell Server, to type it again."
    private static let accessNote = "Cloudflare Access is asking for a sign-in. Add this server's service token under Settings"

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Cloudflare Access sending the request to its sign-in page is said as that; nothing is sent on to it
        if ServerLink.isAccess(request.url) { completionHandler(nil); loginRefused = true; fail(ServerStream.accessNote); return }
        guard ServerRedirectPolicy.allows(from: response.url, to: request.url) else {
            completionHandler(nil); fail("the server tried to redirect this request to a different or less secure address"); return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        startTime = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Start")).flatMap { Double($0) }
        if let s = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Quality"), !s.isEmpty { onQuality?(s) }
        if status == 401, !retried {
            // the sign-in ran out: sign in again once with the saved password, then ask again
            retried = true
            completionHandler(.cancel)
            session.invalidateAndCancel(); self.session = nil
            switch ServerLink.shared.signIn(ServerLink.base(of: url)) {
            case .ok: open()
            case .access: loginRefused = true; fail(ServerStream.accessNote)
            case .wrongPassword: loginRefused = true; fail(ServerStream.refusedNote)
            case .locked: loginRefused = true; fail("the server is refusing sign-ins for five minutes after too many wrong passwords")
            case .needsSetup: loginRefused = true; fail("the server has no password yet")
            case .unreachable(let why): fail(why)
            }
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !closed, session === self.session else { return }
        guard status == 200 else { if problem.count < 4000 { problem.append(data) }; return }
        let ok = boxes.take(data) { type, body in
            switch type {
            case "moov": self.header(body)
            case "moof":
                // the picture's length on screen sits in the "trun" box: flags, count, offset, then the duration
                if let p = Boxes.find("trun", in: body), p + 16 <= body.endIndex {
                    self.duration = Double(UInt32(body[p + 12]) << 24 | UInt32(body[p + 13]) << 16 | UInt32(body[p + 14]) << 8 | UInt32(body[p + 15]))
                }
            case "mdat": self.picture(body)
            default: break
            }
        }
        if !ok { fail("the server sent something that is not video") }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !closed, session === self.session else { return }
        if status != 200, status != 0 {
            let said = ((try? JSONSerialization.jsonObject(with: problem)) as? [String: Any])?["error"] as? String
            fail(said.map { $0.prefix(1).lowercased() + $0.dropFirst() } ?? "the server answered \(status)")
        } else {
            cutOff = error != nil || boxes.partial
            let why = error.map { $0.localizedDescription } ?? (boxes.partial ? "the last picture came only in part"
                : paced ? "that is the end of this stretch of recording" : "the server ended the picture")
            // recorded pictures arrive up to a second before they are due: the last of them are shown before the end is said
            if paced, waiting > 0 { endWhy = why } else { fail(why) }
        }
    }

    /// The video's settings, from the header the server sends first.
    private func header(_ b: ArraySlice<UInt8>) {
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        if let p = Boxes.find("avcC", in: b) {
            guard p + 8 <= b.endIndex else { fail("the server's video header is damaged"); return }
            let n = u16(p + 6)
            let s = p + 8
            guard s + n + 3 <= b.endIndex else { fail("the server's video header is damaged"); return }
            let m = u16(s + n + 1), t = s + n + 3
            guard t + m <= b.endIndex else { fail("the server's video header is damaged"); return }
            codec = .h264
            onParams?(.h264, [Data(b[s..<(s + n)]), Data(b[t..<(t + m)])])
        } else if let p = Boxes.find("hvcC", in: b) {
            var i = p + 23, sets = [Data]()
            for _ in 0..<3 {
                guard i + 5 <= b.endIndex else { fail("the server's video header is damaged"); return }
                let n = u16(i + 3)
                guard i + 5 + n <= b.endIndex else { fail("the server's video header is damaged"); return }
                sets.append(Data(b[(i + 5)..<(i + 5 + n)]))
                i += 5 + n
            }
            codec = .h265
            onParams?(.h265, sets)
        }
    }

    private func picture(_ b: ArraySlice<UInt8>) {
        var nals = [Data](), key = false
        var i = b.startIndex
        while i + 4 <= b.endIndex {
            let n = Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
            guard n > 0, i + 4 + n <= b.endIndex else { break }
            let first = b[i + 4]
            if codec == .h264 { if first & 0x1f == 5 { key = true } } else { let t = (first >> 1) & 0x3f; if t >= 16 && t <= 21 { key = true } }
            nals.append(Data(b[(i + 4)..<(i + 4 + n)]))
            i += 4 + n
        }
        guard !nals.isEmpty else { return }
        guard paced else { onAU?(nals, key); return }
        let now = Date().timeIntervalSince1970
        if began == 0 { began = now }
        // when this picture was recorded: the first one's moment, and the lengths of those since (a server asked
        // with `gaps=1` writes a break in the recording at its true length; an older one says a second at most)
        let at = startTime.map { $0 + media }
        if let from = showFrom, let lead = onLeadIn, let at, at < from - StepTime.slack {
            // before the moment wanted: decoded unseen, and not counted in the pace of what follows
            media += PictureLength.seconds(ticks: duration)
            ledIn = true
            lead(nals, key, at)
            return
        }
        if ledIn {
            // The first picture shown. The clock of the footage starts here, a moment late: the server sends no
            // more than a second ahead of its own clock, which started at the complete picture, so without this
            // every picture would be due the instant it arrives.
            ledIn = false; showFrom = nil
            began = now + 0.25; paceFrom = media
        }
        let wait = unpaced ? 0 : PlaybackSpeed.wait(media: media - paceFrom, elapsed: now - began, rate: rate)
        media += PictureLength.seconds(ticks: duration)
        if wait > 0.005 {
            waiting += 1
            q.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                self.waiting -= 1
                if !self.closed { self.hand(nals, key, at) }
                if self.waiting == 0, let why = self.endWhy { self.endWhy = nil; self.fail(why) }
            }
        } else { hand(nals, key, at) }
    }

    private func hand(_ nals: [Data], _ key: Bool, _ at: Double?) {
        if let onPicture { onPicture(nals, key, at) } else { onAU?(nals, key) }
    }
}

/// One camera's live sound from a Camdwell server.
final class ServerSound: NSObject, URLSessionDataDelegate {
    private let url: URL
    private var aac: Bool
    private var rate: Int
    /// Recorded footage: the server says what kind of sound it is as it answers, and silence is no fault.
    private let recorded: Bool
    private let player: SoundPlayer
    private var session: URLSession?
    private var boxes = Boxes()
    private var odd = Data()
    private var status = 0
    private var channels = 1
    private var bytes = 0
    private var retried = false
    /// Told, on any thread, what the user should know when sound is not arriving ("" when it is).
    var onNote: ((String) -> Void)?

    /// `kind` is what the server said the camera sends: "aac" or "pcm".
    init?(live: URL, kind: String, rate: Int, into player: SoundPlayer) {
        let id = live.deletingPathExtension().lastPathComponent
        guard let u = URL(string: ServerLink.base(of: live) + "/audio/" + id + (kind == "aac" ? ".m4a" : ".pcm")) else { return nil }
        url = u; aac = kind == "aac"; self.rate = rate; self.player = player; recorded = false
    }

    /// The sound kept with recorded footage, from a moment on. `play` is the footage's own address.
    init?(play: URL, from t: Double, into player: SoundPlayer) {
        let id = play.deletingPathExtension().lastPathComponent
        guard let u = URL(string: ServerLink.base(of: play) + "/audio/" + id + ".snd?t=\(t)") else { return nil }
        url = u; aac = false; rate = 8000; self.player = player; recorded = true
    }

    func start() {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        let s = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: ServerLink.shared.request(url)).resume()
        // sound that has not started after a while is said so, with what the server answered
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.session === s, self.bytes == 0, !self.recorded else { return }
            self.onNote?(self.status == 0 ? "No sound yet: the server has not answered the request for it." : "No sound yet: the server accepted the request but has sent nothing.")
        }
    }

    func stop() { session?.invalidateAndCancel(); session = nil }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if ServerLink.isAccess(request.url) { completionHandler(nil); onNote?("No sound: Cloudflare Access turned the request away."); return }
        guard ServerRedirectPolicy.allows(from: response.url, to: request.url) else {
            completionHandler(nil); onNote?("Sound was stopped because the server redirected to a different or less secure address."); return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let h = response as? HTTPURLResponse
        status = h?.statusCode ?? 0
        channels = Int(h?.value(forHTTPHeaderField: "X-Channels") ?? "") ?? 1
        if recorded {
            aac = (h?.value(forHTTPHeaderField: "Content-Type") ?? "").contains("audio/mp4")
            rate = Int(h?.value(forHTTPHeaderField: "X-Rate") ?? "") ?? rate
        }
        if status == 401, !retried {
            // the sign-in ran out: sign in again once (the same single request every tile shares), then ask again
            retried = true
            completionHandler(.cancel)
            let base = ServerLink.base(of: url)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self, self.session != nil else { return }
                if ServerLink.shared.signIn(base) == .ok { self.stop(); self.start() }
                else { self.onNote?("No sound: the server refused the saved password.") }
            }
            return
        }
        if ServerLink.isAccess(response.url) || ServerLink.isAccess(ServerLink.redirectTarget(response)) { onNote?("No sound: Cloudflare Access turned the request away.") }
        else if status != 200, !recorded { onNote?("No sound: the server answered \(status) for this camera's sound.") }
        else if status == 404, recorded { onNote?("This recording has no sound.") }
        completionHandler(status == 200 ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === self.session else { return }
        if !recorded, status == 200 || status == 0 { onNote?("The sound stopped: \(error?.localizedDescription ?? "the server ended it").") }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard status == 200, session === self.session else { return }
        if bytes == 0 { onNote?("") }
        bytes += data.count
        if aac {
            let f = AudioFormat(kind: .aac, rate: rate, channels: channels)
            _ = boxes.take(data) { type, body in if type == "mdat", !body.isEmpty { self.player.feed(f, Data(body)) } }
        } else {
            // 16-bit samples: a piece that ends half-way through one waits for its other half
            var d = odd + data
            odd = d.count % 2 == 1 ? d.suffix(1) : Data()
            if d.count % 2 == 1 { d.removeLast() }
            if !d.isEmpty { player.feedPCM16(rate: rate, d) }
        }
    }
}
