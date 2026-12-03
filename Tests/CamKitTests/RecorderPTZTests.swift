#if canImport(XCTest)
import XCTest
@testable import CamKit

final class RecorderPTZTests: XCTestCase {
    func testSpeedsBecomeTheRecordersScaleAndStayInRange() {
        XCTAssertEqual(RecorderPTZ.moveBody(pan: 0.5, tilt: -0.5, zoom: 0), "<PTZData><pan>50</pan><tilt>-50</tilt><zoom>0</zoom></PTZData>")
        XCTAssertEqual(RecorderPTZ.moveBody(pan: 7, tilt: -7, zoom: .nan), "<PTZData><pan>100</pan><tilt>-100</tilt><zoom>0</zoom></PTZData>")
    }

    /// A recorder lists every slot; only the views that are switched on are offered.
    func testOnlySavedViewsAreListed() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" ?>
        <PTZPresetList version="1.0" xmlns="http://www.hikvision.com/ver20/XMLSchema">
        <PTZPreset version="1.0" xmlns="http://www.hikvision.com/ver20/XMLSchema"><enabled>true</enabled><id>1</id><presetName>Gate</presetName></PTZPreset>
        <PTZPreset version="1.0" xmlns="http://www.hikvision.com/ver20/XMLSchema"><enabled>false</enabled><id>2</id><presetName>Camera27Preset2</presetName></PTZPreset>
        <PTZPreset version="1.0" xmlns="http://www.hikvision.com/ver20/XMLSchema"><enabled>true</enabled><id>6</id><presetName></presetName></PTZPreset>
        </PTZPresetList>
        """
        let got = RecorderPTZ.presets(in: xml)
        XCTAssertEqual(got.map(\.id), ["1", "6"])
        XCTAssertEqual(got.map(\.name), ["Gate", "View 6"])
        XCTAssertTrue(RecorderPTZ.presets(in: "<PTZPresetList></PTZPresetList>").isEmpty)
    }

    func testAChannelNeedsARealAddressAndNumber() {
        XCTAssertNil(RecorderPTZ(host: "not an address", channel: 1, Credentials(user: "a", password: "b")))
        XCTAssertNil(RecorderPTZ(host: "192.168.2.105", channel: 0, Credentials(user: "a", password: "b")))
        XCTAssertEqual(RecorderPTZ(host: "192.168.2.105:8080", channel: 27, Credentials(user: "a", password: "b"))?.port, 8080)
    }
}
#endif
