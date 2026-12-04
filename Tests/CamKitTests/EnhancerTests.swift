#if canImport(XCTest)
import XCTest
@testable import CamKit

final class EnhancerTests: XCTestCase {
    private struct Rand { var s: UInt64 = 0x9E3779B97F4A7C15
        mutating func next() -> Float { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Float(Int64(bitPattern: s) >> 40) / Float(1 << 23) } }

    private func db(_ x: ArraySlice<Float>) -> Double {
        let p = x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(x.count, 1))
        return 10 * log10(max(p, 1e-20))
    }

    private func run(_ e: Enhancer, _ x: [Float], piece: Int = 160) -> [Float] {
        var out: [Float] = []
        var i = 0
        while i < x.count { var p = Array(x[i..<min(i + piece, x.count)]); e.process(&p); out += p; i += piece }
        return out
    }

    /// A voice-like tone that comes and goes every half second, over steady hiss.
    private func speechOverHiss(rate: Int, seconds: Int, tone: Float, hiss: Float) -> [Float] {
        var r = Rand()
        return (0..<(rate * seconds)).map { i in
            let t = Double(i) / Double(rate)
            let on = Int(t * 2) % 2 == 1
            return hiss * r.next() + (on ? tone * Float(sin(2 * Double.pi * 700 * t) + 0.5 * sin(2 * Double.pi * 1900 * t)) : 0)
        }
    }

    func testOffChangesNothing() {
        let x = speechOverHiss(rate: 8000, seconds: 1, tone: 0.2, hiss: 0.05)
        XCTAssertEqual(run(Enhancer(rate: 8000, settings: EnhancerSettings(on: false)), x), x)
    }

    func testSameNumberOfSamplesWhateverThePieces() {
        let x = speechOverHiss(rate: 8000, seconds: 2, tone: 0.2, hiss: 0.05)
        let a = run(Enhancer(rate: 8000, settings: EnhancerSettings(on: true)), x, piece: 160)
        let b = run(Enhancer(rate: 8000, settings: EnhancerSettings(on: true)), x, piece: 1024)
        let c = run(Enhancer(rate: 8000, settings: EnhancerSettings(on: true)), x, piece: 37)
        XCTAssertEqual(a.count, x.count); XCTAssertEqual(b.count, x.count); XCTAssertEqual(c.count, x.count)
        for i in stride(from: 0, to: x.count, by: 97) { XCTAssertEqual(a[i], b[i], accuracy: 1e-4); XCTAssertEqual(a[i], c[i], accuracy: 1e-4) }
    }

    func testWithEveryAmountAtNothingTheSoundComesThroughAsItWas() {
        let x = speechOverHiss(rate: 16000, seconds: 2, tone: 0.2, hiss: 0.02)
        let e = Enhancer(rate: 16000, settings: EnhancerSettings(on: true, noise: 0, voice: 0, boost: 0, rumble: 0, echo: 0))
        let y = run(e, x)
        let delay = 512                                                       // one 512-sample frame
        for i in stride(from: 4000, to: x.count - delay, by: 53) { XCTAssertEqual(y[i + delay], x[i], accuracy: 1e-3) }
    }

    func testHissIsTurnedDownAndTheVoiceKept() {
        for rate in [8000, 16000, 48000] {
            let x = speechOverHiss(rate: rate, seconds: 8, tone: 0.2, hiss: 0.03)
            let y = run(Enhancer(rate: rate, settings: EnhancerSettings(on: true, noise: 1, voice: 0, boost: 0, rumble: 0, echo: 0)), x)
            // the seventh second: quiet from 6.1 to 6.4, the tone from 6.6 to 6.9
            let q = (rate * 61 / 10)..<(rate * 64 / 10), t = (rate * 66 / 10)..<(rate * 69 / 10)
            XCTAssertLessThan(db(y[q]), db(x[q]) - 12, "hiss at \(rate)")
            XCTAssertGreaterThan(db(y[t]), db(x[t]) - 2.5, "voice at \(rate)")
        }
    }

    func testHalfStrengthTakesLessThanFull() {
        let x = speechOverHiss(rate: 8000, seconds: 8, tone: 0.2, hiss: 0.03)
        let q = 48800..<51200
        let half = run(Enhancer(rate: 8000, settings: EnhancerSettings(on: true, noise: 0.5, voice: 0, boost: 0, rumble: 0, echo: 0)), x)
        let full = run(Enhancer(rate: 8000, settings: EnhancerSettings(on: true, noise: 1, voice: 0, boost: 0, rumble: 0, echo: 0)), x)
        XCTAssertLessThan(db(half[q]), db(x[q]) - 5)
        XCTAssertLessThan(db(full[q]), db(half[q]) - 4)
    }

    func testRumbleIsCut() {
        let rate = 8000
        let hum = (0..<(rate * 2)).map { Float(0.3 * sin(2 * Double.pi * 50 * Double($0) / Double(rate))) }
        let voice = (0..<(rate * 2)).map { Float(0.3 * sin(2 * Double.pi * 1000 * Double($0) / Double(rate))) }
        let s = EnhancerSettings(on: true, noise: 0, voice: 0, boost: 0, rumble: 1, echo: 0)
        let a = run(Enhancer(rate: rate, settings: s), hum), b = run(Enhancer(rate: rate, settings: s), voice)
        XCTAssertLessThan(db(a[rate...]), db(hum[rate...]) - 24)
        XCTAssertGreaterThan(db(b[rate...]), db(voice[rate...]) - 1)
    }

    func testVoiceLiftRaisesTheMiddleAndLeavesTheBottom() {
        let rate = 16000
        func tone(_ f: Double) -> [Float] { (0..<(rate * 2)).map { Float(0.05 * sin(2 * Double.pi * f * Double($0) / Double(rate))) } }
        let s = EnhancerSettings(on: true, noise: 0, voice: 1, boost: 0, rumble: 0, echo: 0)
        let mid = tone(2600), low = tone(60)
        XCTAssertGreaterThan(db(run(Enhancer(rate: rate, settings: s), mid)[rate...]), db(mid[rate...]) + 5.5)
        XCTAssertEqual(db(run(Enhancer(rate: rate, settings: s), low)[rate...]), db(low[rate...]), accuracy: 1)
    }

    func testQuietSoundIsBroughtUpAndNothingPassesFullVolume() {
        let rate = 8000
        // a very quiet voice over quieter hiss, then a sudden bang
        var x = speechOverHiss(rate: rate, seconds: 8, tone: 0.006, hiss: 0.0005)
        for i in (rate * 7)..<(rate * 7 + 800) { x[i] = (i % 16 < 8 ? 0.9 : -0.9) }
        let y = run(Enhancer(rate: rate, settings: EnhancerSettings(on: true, noise: 0, voice: 0, boost: 1, rumble: 0, echo: 0)), x)
        let t = (rate * 66 / 10)..<(rate * 69 / 10)
        XCTAssertGreaterThan(db(y[t]), db(x[t]) + 15)
        XCTAssertLessThanOrEqual(y.map { abs($0) }.max() ?? 0, 1.0)
        // the gaps between the words are not filled with hiss lifted as far as the words were
        let q = (rate * 61 / 10)..<(rate * 64 / 10)
        XCTAssertLessThan(db(y[q]), db(y[t]) - 15)
    }

    func testChangingAnAmountWhilePlayingDoesNotClick() {
        let rate = 8000
        let x = (0..<(rate * 2)).map { Float(0.2 * sin(2 * Double.pi * 440 * Double($0) / Double(rate))) }
        let e = Enhancer(rate: rate, settings: EnhancerSettings(on: true, noise: 0, voice: 0.2, boost: 0, rumble: 0.2, echo: 0))
        var out: [Float] = []
        var i = 0
        while i < x.count {
            if i == rate { e.settings.voice = 0.3; e.settings.rumble = 0.3 }
            var p = Array(x[i..<(i + 160)]); e.process(&p); out += p; i += 160
        }
        var worst: Float = 0
        for k in (rate - 400)..<(rate + 800) { worst = max(worst, abs(out[k] - out[k - 1])) }
        XCTAssertLessThan(worst, 0.12)                                         // a 440 Hz tone at 0.2 steps by 0.07 at most
    }

    /// A room's ring: every sound comes again, fading, for half a second after it.
    func testTheRoomsRingIsTurnedDownAndTheVoiceItselfKept() {
        let rate = 8000
        var r = Rand()
        var x = [Float](repeating: 0, count: rate * 6)
        // a burst of sound every second, 0.2 s long, each followed by its own decaying ring
        for sec in 0..<6 { for i in 0..<(rate / 5) { x[sec * rate + i] = 0.3 * r.next() } }
        var room = x
        for i in 0..<room.count { var j = 1; while j <= 40, i - j * 100 >= 0 { room[i] += 0.5 * powf(0.84, Float(j)) * x[i - j * 100] * (j % 2 == 0 ? 1 : -1); j += 1 } }
        let y = run(Enhancer(rate: rate, settings: EnhancerSettings(on: true, noise: 0, voice: 0, boost: 0, rumble: 0, echo: 1)), room)
        let d = 256
        let burst = (4 * rate + 400)..<(4 * rate + 1500), tail = (4 * rate + 2200)..<(4 * rate + 4000)
        XCTAssertGreaterThan(db(y[(burst.lowerBound + d)..<(burst.upperBound + d)]), db(room[burst]) - 5)
        XCTAssertLessThan(db(y[(tail.lowerBound + d)..<(tail.upperBound + d)]), db(room[tail]) - 6)
    }

    /// Noise reduction's own fault is "musical noise": odd pitches let through for an instant, heard as tinny chirps.
    func testSteadyNoiseComesOutSteadyNotChirping() {
        let rate = 8000
        var r = Rand()
        let x = (0..<(rate * 8)).map { _ in 0.05 * r.next() }
        let y = run(Enhancer(rate: rate, settings: EnhancerSettings(on: true, noise: 0.8, voice: 0, boost: 0, rumble: 0, echo: 0.5)), x)
        var blocks: [Double] = []
        var k = rate * 2
        while k + 160 <= y.count { blocks.append(db(y[k..<(k + 160)])); k += 160 }
        blocks.sort()
        XCTAssertLessThan(blocks[blocks.count * 99 / 100] - blocks[blocks.count / 2], 5)
        XCTAssertLessThan(blocks[blocks.count / 2], db(x[(rate * 2)...]) - 25)
    }

    /// A muted microphone, or a gap a camera fills with zeros, must not teach the enhancer that there is no noise.
    func testSilenceBeforeOrDuringTheSoundDoesNotSwitchNoiseReductionOff() {
        let rate = 8000
        var r = Rand()
        let hiss = (0..<(rate * 4)).map { _ in 0.03 * r.next() }
        let zeros = [Float](repeating: 0, count: rate * 12)
        let s = EnhancerSettings(on: true, noise: 1, voice: 0, boost: 0, rumble: 0, echo: 0)
        // silence first, then hiss
        let a = run(Enhancer(rate: rate, settings: s), [Float](repeating: 0, count: rate) + hiss)
        XCTAssertLessThan(db(a[(rate * 3)...]), db(hiss[(rate * 2)...]) - 20)
        // hiss, twelve seconds of nothing, hiss again: within a second it is turned down as before
        let b = run(Enhancer(rate: rate, settings: s), hiss + zeros + hiss)
        XCTAssertLessThan(db(b[(rate * 17)...]), db(hiss[(rate * 2)...]) - 20)
    }

    func testOneBadSampleDoesNotSpoilWhatFollows() {
        let rate = 8000
        var x = speechOverHiss(rate: rate, seconds: 3, tone: 0.2, hiss: 0.03)
        x[4000] = .nan; x[4001] = .infinity; x[4002] = -1e30
        let y = run(Enhancer(rate: rate, settings: EnhancerSettings(on: true, noise: 0.5, voice: 0.5, boost: 0.5, rumble: 0.5, echo: 0.5)), x)
        XCTAssertTrue(y.allSatisfy { $0.isFinite && abs($0) <= 1 })
        XCTAssertGreaterThan(db(y[(rate * 2)...]), -60)                        // and there is still sound afterwards
    }

    /// With nothing but hiss coming in, Loudness has nothing to bring up.
    func testLoudnessLeavesHissAlone() {
        let rate = 8000
        var r = Rand()
        let hiss = (0..<(rate * 30)).map { _ in 0.004 * r.next() }
        for noise in [0.0, 0.15] {
            let y = run(Enhancer(rate: rate, settings: EnhancerSettings(on: true, noise: noise, voice: 0, boost: 1, rumble: 0, echo: 0)), hiss)
            XCTAssertLessThan(db(y[(rate * 20)...]), db(hiss[(rate * 20)...]) + 3, "noise \(noise)")
        }
    }

    func testACameraCanHaveAmountsOfItsOwn() {
        let d = UserDefaults(suiteName: "enhancer-test-\(UUID().uuidString)")!
        d.set(true, forKey: EnhancerSettings.keys.on); d.set(0.3, forKey: EnhancerSettings.keys.noise)
        XCTAssertEqual(EnhancerSettings.saved(for: "a", d).noise, 0.3)             // none of its own: the usual
        XCTAssertFalse(EnhancerSettings.hasOwn("a", d))
        var s = EnhancerSettings.saved(for: "a", d); s.noise = 0.8; s.echo = 0.1; s.save(for: "a", d)
        XCTAssertTrue(EnhancerSettings.hasOwn("a", d))
        XCTAssertEqual(EnhancerSettings.saved(for: "a", d).noise, 0.8)
        XCTAssertEqual(EnhancerSettings.saved(for: "a", d).echo, 0.1)
        XCTAssertTrue(EnhancerSettings.saved(for: "a", d).on)                      // never switched itself: it follows the usual switch
        EnhancerSettings.setOn(false, for: "a", d)                                 // each camera has a switch of its own
        XCTAssertFalse(EnhancerSettings.saved(for: "a", d).on)
        XCTAssertTrue(EnhancerSettings.saved(for: "b", d).on && EnhancerSettings.saved(d).on)
        EnhancerSettings.setOn(true, for: "a", d); d.set(false, forKey: EnhancerSettings.keys.on)
        XCTAssertTrue(EnhancerSettings.isOn(for: "a", d))
        XCTAssertFalse(EnhancerSettings.isOn(for: "b", d) || EnhancerSettings.isOn(for: nil, d))
        d.set(true, forKey: EnhancerSettings.keys.on)
        XCTAssertEqual(EnhancerSettings.saved(for: "b", d).noise, 0.3)             // another camera is untouched
        XCTAssertEqual(EnhancerSettings.saved(for: nil, d).noise, 0.3)
        s.saveAsUsual(d)
        XCTAssertEqual(EnhancerSettings.saved(for: "b", d).noise, 0.8)
        EnhancerSettings.forget("a", d)
        XCTAssertFalse(EnhancerSettings.hasOwn("a", d))
        d.set(0.2, forKey: EnhancerSettings.keys.noise)
        XCTAssertEqual(EnhancerSettings.saved(for: "a", d).noise, 0.2)
    }

    func testSavedSettings() {
        let d = UserDefaults(suiteName: "enhancer-test-\(UUID().uuidString)")!
        XCTAssertEqual(EnhancerSettings.saved(d), EnhancerSettings())
        d.set(true, forKey: EnhancerSettings.keys.on); d.set(0.9, forKey: EnhancerSettings.keys.noise); d.set(7.0, forKey: EnhancerSettings.keys.boost)
        let s = EnhancerSettings.saved(d)
        XCTAssertTrue(s.on); XCTAssertEqual(s.echo, 0.25); XCTAssertEqual(s.noise, 0.9); XCTAssertEqual(s.boost, 1); XCTAssertEqual(s.voice, 0.7)
    }
}
#endif
