import Foundation
import CamKit

/// One short-lived observation per camera. No image data or history.
final class LiveBoxes {
    private struct Sample {
        let at: Double
        let boxes: [Recognition.Seen]
    }
    private let lock = NSLock()
    private var recent = [String:Sample]()

    func put(_ id: String, _ at: Double, _ boxes: [Recognition.Seen]) {
        guard !boxes.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        if let old = recent[id], old.at > at { return }
        if recent.count >= 512 { recent = recent.filter { $0.value.at > at - 2.5 } }
        if recent.count < 512 || recent[id] != nil {
            recent[id] = Sample(at:at,boxes:Array(boxes.prefix(16)))
        }
    }

    func current(_ cameras: [Camera]) -> [String:Any] {
        let now = Date().timeIntervalSince1970
        lock.lock()
        recent = recent.filter { now >= $0.value.at && now - $0.value.at < 2.5 }
        let snapshot = recent
        lock.unlock()
        var result = [String:Any]()
        for c in cameras where c.liveOnly != true && c.detect != "off" {
            guard let s = snapshot[c.id] else { continue }
            result[c.id] = ["ttl":max(0,Int(1000*(2.5 - (now-s.at)))),
                            "boxes":s.boxes.map { ["label":$0.label,"score":$0.score,"rect":$0.box] as [String:Any] }]
        }
        return result
    }
}
