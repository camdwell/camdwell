import Foundation
import Testing
import CamKit

struct RecordingPlanTests {
    @Test func slots() {
        var p = RecordingPlan()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        p.week = "e-" + String(repeating:"c",count:334)
        #expect(p.valid)
        let monday = 4.0 * 86400
        #expect(p.mode(monday-1,calendar:cal) == "c")
        #expect(p.mode(monday+1799,calendar:cal) == "e")
        #expect(p.mode(monday+1800,calendar:cal) == "-")
        p.week += "-"
        #expect(!p.valid)
    }
    @Test func eventWindow() {
        var p = RecordingPlan()
        p.before = 3; p.after = 2; p.week = String(repeating:"e",count:336)
        let signals = RecordingSignals(["a":p]), gate = RecordingGate("a",signals,limit:4)
        var out = [Double](), stops = 0
        func packet(_ time:Double,_ key:Bool) {
            gate.push(key:key,bytes:1,at:time,finish:{stops += 1}) { out.append($0) }
        }
        packet(1,true);packet(2,false);packet(3,true);packet(4,false)
        signals.trigger("a",5)
        packet(5,false);signals.trigger("a",6);packet(7,true);packet(8,false)
        // from the complete picture before the time asked for, and on past the event to the next complete one
        #expect(out == [1,2,3,4,5,7,8])
        #expect(stops == 0)
        packet(9,true)
        #expect(stops == 1)
        packet(9.1,false);packet(9.2,false);packet(9.3,false)
        #expect(out.last == 8)
        packet(9.4,false)                       // more than can be held: recorded, not thrown away
        #expect(out.suffix(5) == [9,9.1,9.2,9.3,9.4])
        signals.trigger("a",10);packet(10,false);packet(11,true)
        #expect(out.suffix(2) == [10,11])
        p.week = String(repeating:"-",count:336)
        signals.set("a",p);packet(12,true);signals.trigger("a",13);packet(13,true)
        #expect(stops == 2)
        #expect(out.last == 11)
        signals.set("a",RecordingPlan());packet(14,false);packet(15,true)
        #expect(out.last == 15)
    }
    private func events(before: Int = 5, after: Int = 20) -> RecordingPlan {
        var p = RecordingPlan()
        p.before = before; p.after = after; p.week = String(repeating: "e", count: 336)
        return p
    }
    /// One picture a second with a complete one every `every` seconds; what was kept, and how many recordings ended.
    private func run(_ p: RecordingPlan, every: Int, seconds: Int, _ at: (Int, RecordingSignals) -> Void) -> (kept: [Int], ends: Int) {
        let signals = RecordingSignals(["a": p]), gate = RecordingGate("a", signals)
        var kept = [Int](), ends = 0
        for t in 0..<seconds {
            at(t, signals)
            gate.push(key: t % every == 0, bytes: 1000, at: Double(t), finish: { ends += 1 }) { kept.append(Int($0)) }
        }
        return (kept, ends)
    }
    @Test("an event is kept whole from a camera that sends a complete picture only every half minute or minute", arguments: [30, 60], [0, 5])
    func farKeyframes(every: Int, before: Int) {
        let out = run(events(before: before), every: every, seconds: every * 6) { t, s in
            if t == every * 2 + 20 { s.trigger("a", Double(t)) }
        }
        #expect(out.kept.first == every * 2 && out.ends == 1)
        #expect(out.kept == Array(every * 2 ..< every * (every == 30 ? 4 : 3)))
    }
    @Test("a loss among pictures held back is told in its turn, and settings held back outlive it")
    func lossInTurn() {
        let signals = RecordingSignals(["a": events(before: 5, after: 5)]), gate = RecordingGate("a", signals)
        var log = [String]()
        func packet(_ t: Int, _ key: Bool) { gate.push(key: key, bytes: 1, at: Double(t), finish: { log.append("end") }) { log.append("\(Int($0))") } }
        gate.loss { log.append("loss") }
        #expect(log == ["loss"]); log = []
        packet(0, true); packet(1, false)
        gate.settings(ends: false, finish: {}) { log.append("set") }
        gate.loss { log.append("loss") }
        packet(2, false)
        #expect(log.isEmpty)
        signals.trigger("a", 3); packet(3, false)
        #expect(log == ["0", "1", "set", "loss", "2", "3"])
        log = []
        gate.reset { }
        packet(20, true); gate.settings(ends: false, finish: {}) { log.append("set") }; gate.loss { log.append("loss") }
        gate.reset { }
        #expect(log == ["set"])
    }
    @Test("a second event before the next complete picture is recorded too")
    func secondEvent() {
        let out = run(events(after: 5), every: 60, seconds: 300) { t, s in
            if t == 70 || t == 100 { s.trigger("a", Double(t)) }
        }
        #expect(out.kept == Array(60..<120) && out.ends == 1)
    }
    @Test("a changed plan leaves an event under way alone; turning recording off ends it")
    func changedPlan() {
        let out = run(events(), every: 10, seconds: 100) { t, s in
            if t == 30 { s.trigger("a", 30) }
            if t == 35 { s.set("a", self.events(before: 3, after: 25)) }
        }
        #expect(out.kept == Array(20..<60) && out.ends == 1)
        let off = run(events(), every: 10, seconds: 100) { t, s in
            var p = self.events(); p.week = String(repeating: "-", count: 336)
            if t == 30 { s.trigger("a", 30) }
            if t == 35 { s.set("a", p) }
        }
        #expect(off.kept == Array(20..<35) && off.ends == 1)
        let always = run(events(), every: 10, seconds: 50) { t, s in if t == 25 { s.set("a", RecordingPlan()) } }
        #expect(always.kept == Array(10..<50) || always.kept == Array(20..<50), "\(always.kept)")
    }
    @Test("changed settings alone end nothing; a changed picture size does")
    func settingsWhileRecording() {
        let gate = RecordingGate("a", RecordingSignals())
        var log = [String]()
        func packet(_ t: Double, _ key: Bool) { gate.push(key: key, bytes: 1, at: t, finish: { log.append("end") }) { log.append("\(Int($0))") } }
        func change(_ name: String, ends: Bool) { gate.settings(ends: ends, finish: { log.append("end") }) { log.append(name) } }
        change("A", ends: true); packet(1, true); packet(2, false)
        change("B", ends: false); packet(3, false); packet(4, true)
        #expect(log == ["A", "1", "2", "B", "3", "4"])
        change("C", ends: true); packet(5, false); packet(6, true)      // nothing of the new size until a complete picture
        #expect(log == ["A", "1", "2", "B", "3", "4", "end", "C", "6"])
    }
    @Test("what is held back for an event survives changed settings, each picture under its own")
    func settingsWhileWaiting() {
        var p = RecordingPlan()
        p.before = 3; p.after = 2; p.week = String(repeating: "e", count: 336)
        let signals = RecordingSignals(["a": p]), gate = RecordingGate("a", signals)
        var log = [String]()
        func packet(_ t: Double, _ key: Bool) { gate.push(key: key, bytes: 1, at: t, finish: { log.append("end") }) { log.append("\(Int($0))") } }
        func change(_ name: String, ends: Bool = false) { gate.settings(ends: ends, finish: { log.append("end") }) { log.append(name) } }
        change("A", ends: true); packet(1, true); packet(2, false)
        change("B"); packet(3, true); change("C"); packet(4, true)
        signals.trigger("a", 6); packet(6, false)
        #expect(log == ["A", "B", "3", "C", "4", "6"])                  // 1 and 2 were too old, but B was still made known
        packet(8, true)
        #expect(log.last == "end")
        log = []
        change("D"); packet(9, true); change("E", ends: true)           // a new size: what was held back goes
        #expect(log == ["E"] || log == ["D", "E"], "\(log)")
        packet(10, true); signals.trigger("a", 10); packet(11, false)
        #expect(log.suffix(3) == ["E", "10", "11"], "\(log)")
    }
    @Test func shapes() {
        let main = FakeClip.load(.h265, .main), small = FakeClip.load(.h265, .sub), old = FakeClip.load(.h264, .main)
        let other = [main.sets[0], main.otherRate, main.sets[2]]
        #expect(other != main.sets && FMP4.sameShape((.h265, main.sets), (.h265, other)))
        // the same from a real camera, which goes from 25 pictures a second down to 19 in the dark
        func real(_ rate: String) -> [Data] {
            ["40010c01ffff014000000300800000030000030099ac09",
             "420101014000000300800000030000030099a003c08010e58dae4b2b66b9713705010504000003000400000300" + rate + "fe2c4a",
             "4401c0e63c0cc9"].map { h in Data(stride(from: 0, to: h.count, by: 2).map { i in
                UInt8(h.dropFirst(i).prefix(2), radix: 16)! }) }
        }
        #expect(FMP4.track(.h265, real("64")) != nil)
        for rate in ["60", "5c", "58", "54", "50", "4c"] { #expect(FMP4.sameShape((.h265, real("64")), (.h265, real(rate)))) }
        #expect(!FMP4.sameShape((.h265, main.sets), (.h265, small.sets)))
        #expect(!FMP4.sameShape((.h265, main.sets), (.h264, old.sets)))
        #expect(!FMP4.sameShape((.h264, []), (.h265, main.sets)))
        #expect(!FMP4.sameShape((.h265, [Data([1])]), (.h265, main.sets)))
    }
    @Test func zones() {
        var p = RecordingPlan()
        p.zones = [[[0,0],[0.5,0],[0.5,1],[0,1]]]
        let mask = p.mask(width:160,height:96)
        func moved(_ start:Int) -> Bool {
            let m = MotionDetector(width:160,height:96)
            var a = [UInt8](repeating:40,count:160*96)
            for _ in 0..<15 { _ = a.withUnsafeBufferPointer { m.feed($0,mask:mask) } }
            for y in 32..<64 { for x in start..<(start+32) { a[y*160+x] = 210 } }
            return a.withUnsafeBufferPointer { m.feed($0,mask:mask) }.moving
        }
        #expect(moved(16))
        #expect(!moved(96))
        p.zones = [[[0,0],[0,0],[0,1]]]
        #expect(!p.valid)
    }
}
