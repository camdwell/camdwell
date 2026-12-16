#if canImport(XCTest)
import XCTest
@testable import CamKit

final class ClipAudioTests: XCTestCase {
    func testRecordedServerNeedsAudioInputEvenWithoutLiveHints() {
        XCTAssertTrue(ClipAudio.needsTrack(directAudio: false, liveAudio: false, serverPath: "/play/123.mp4"))
    }

    func testKnownFormatsStillReserveAnInput() {
        XCTAssertTrue(ClipAudio.needsTrack(directAudio: true, liveAudio: false, serverPath: nil))
        XCTAssertTrue(ClipAudio.needsTrack(directAudio: false, liveAudio: true, serverPath: "/live/123.mp4"))
    }

    func testSilentLiveAndDirectVideoStayVideoOnly() {
        for path in [nil, "/live/123.mp4", "/playback/123.mp4"] {
            XCTAssertFalse(ClipAudio.needsTrack(directAudio: false, liveAudio: false, serverPath: path))
        }
    }
}
#endif
