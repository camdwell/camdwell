import Foundation
import CamKit

/// A demonstration camera: a short clip that ships inside the app, played round and round through the same player as
/// a real camera. For trying Camdwell before any camera is added (and for Apple's reviewers, who have none).
final class DemoStream {
    var onParams: ((RTSPClient.Codec, [Data]) -> Void)?
    var onAU: (([Data], Bool) -> Void)?
    var onClose: ((String) -> Void)?
    /// The clip's sound, where it has any: G.711 µ-law at 8000 a second, as most cameras send it, a helping with each picture.
    var onSound: ((Data) -> Void)?
    /// Whether a sound track ships with this clip (it lasts as long as the pictures and goes round with them).
    var hasSound: Bool { Bundle.main.url(forResource: name, withExtension: "ulaw") != nil }
    private var track = Data()

    private let name: String
    private let q: DispatchQueue
    private var timer: DispatchSourceTimer?
    private var frames = [(nals: [Data], key: Bool)]()
    private var at = 0
    static let rate = 12.0

    /// `url` is "demo://demo1" and so on: the name of a clip in the app.
    init(url: URL, queue: DispatchQueue) { name = url.host ?? ""; q = queue }

    func start() {
        q.async { [self] in
            guard let u = Bundle.main.url(forResource: name, withExtension: "h264"), let d = try? Data(contentsOf: u) else {
                onClose?("this demonstration picture is missing from the app"); return
            }
            var sets = [Data](), current = [Data](), key = false
            // the clip is a run of pieces, each after a 00 00 01 marker; a piece of type 9 begins a new picture
            for n in DemoStream.pieces(d) {
                guard let first = n.first else { continue }
                switch first & 0x1f {
                case 9: if !current.isEmpty { frames.append((current, key)); current = []; key = false }
                case 7: if sets.isEmpty { sets.append(n) }
                case 8: if sets.count == 1 { sets.append(n) }
                case 5: key = true; current.append(n)
                case 1: current.append(n)
                default: break
                }
            }
            if !current.isEmpty { frames.append((current, key)) }
            guard sets.count == 2, !frames.isEmpty else { onClose?("this demonstration picture could not be read"); return }
            onParams?(.h264, sets)
            if let u = Bundle.main.url(forResource: name, withExtension: "ulaw"), let t = try? Data(contentsOf: u) { track = t }
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now(), repeating: 1 / DemoStream.rate)
            t.setEventHandler { [weak self] in
                guard let self else { return }
                let f = self.frames[self.at]
                self.onAU?(f.nals, f.key)
                if !self.track.isEmpty {
                    let n = self.track.count, m = self.frames.count
                    let from = self.at * n / m, to = (self.at + 1) * n / m
                    if to > from { self.onSound?(self.track.subdata(in: from..<to)) }
                }
                self.at = (self.at + 1) % self.frames.count
            }
            timer = t
            t.resume()
        }
    }

    /// Called on the player's queue.
    func stop() { timer?.cancel(); timer = nil }

    private static func pieces(_ d: Data) -> [Data] {
        var out = [Data]()
        let b = [UInt8](d), n = b.count
        var i = 0, start = -1
        while i + 2 < n {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                if start >= 0 { var end = i; while end > start, b[end - 1] == 0 { end -= 1 }; out.append(Data(b[start..<end])) }
                start = i + 3; i += 3
            } else { i += 1 }
        }
        if start >= 0, start < n { out.append(Data(b[start..<n])) }
        return out
    }
}
