#if canImport(XCTest)
import XCTest
@testable import CamKit

final class PacerTests: XCTestCase {
    /// Frames made 40 ms apart that arrive in clumps (a pause, then several at once) come out evenly spaced.
    func testClumpsComeOutEven() {
        var p = Pacer()
        var due = [Double]()
        var arrivals = [Double]()
        // 10 seconds at 25 a second; every 25th frame is held up 400 ms and the next ones land right behind it
        for i in 0..<250 {
            let made = Double(i) * 0.04
            let k = i % 25
            let held = k < 10 ? max(0, 0.4 - Double(k) * 0.04) : 0
            let now = 100 + made + held + Double(k < 10 ? k : 0) * 0.001
            arrivals.append(now)
            due.append(p.due(ts: UInt32(i) * 3600, now: now))
        }
        // after the first clump has taught it the wait, spacing is the camera's own
        for i in 60..<250 {
            XCTAssertEqual(due[i] - due[i - 1], 0.04, accuracy: 0.002, "frame \(i)")
            XCTAssertGreaterThanOrEqual(due[i], arrivals[i])
        }
        XCTAssertLessThan(p.wait, 0.6)
        XCTAssertGreaterThan(p.wait, 0.38)
    }

    /// A steady stream is held back only by the shortest wait.
    func testSteadyStreamBarelyWaits() {
        var p = Pacer()
        var last = 0.0
        for i in 0..<500 {
            let now = 5 + Double(i) * 0.04 + (i % 3 == 0 ? 0.01 : 0)
            let d = p.due(ts: 4_294_960_000 &+ UInt32(i) * 3600, now: now)   // the camera's clock wraps on the way
            XCTAssertGreaterThan(d, last); last = d
            XCTAssertLessThanOrEqual(d - now, Pacer.floor + 0.011)
        }
        XCTAssertEqual(p.wait, Pacer.floor, accuracy: 0.001)
    }

    /// A long stall or a jump in the camera's clock starts again rather than waiting for ever.
    func testStallAndJumpStartAgain() {
        var p = Pacer()
        for i in 0..<50 { _ = p.due(ts: UInt32(i) * 3600, now: Double(i) * 0.04) }
        let afterStall = p.due(ts: 50 * 3600, now: 10)             // eight seconds late
        XCTAssertLessThanOrEqual(afterStall - 10, 0.31)
        let afterJump = p.due(ts: 3_000_000_000, now: 10.04)       // the clock leapt
        XCTAssertLessThanOrEqual(afterJump - 10.04, 0.31)
        XCTAssertGreaterThan(afterJump, afterStall)
    }

    /// The wait eases back once the clumps stop.
    func testWaitEasesBack() {
        var p = Pacer()
        _ = p.due(ts: 0, now: 0)
        _ = p.due(ts: 3600, now: 0.54)                              // half a second late
        XCTAssertGreaterThan(p.wait, 0.5)
        for i in 2..<4000 { _ = p.due(ts: UInt32(i) * 3600, now: Double(i) * 0.04) }
        XCTAssertEqual(p.wait, Pacer.floor, accuracy: 0.001)
    }
}
#endif
