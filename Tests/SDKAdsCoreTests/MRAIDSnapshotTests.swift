import XCTest
@testable import SDKAdsCore

final class MRAIDSnapshotTests: XCTestCase {
    private let frame = CGRect(x: 10, y: 80, width: 360, height: 600)

    private func sample(clips: [CGRect] = [], visible: Bool = true, volume: Float? = 0.25) -> MRAIDSnapshot {
        MRAIDSnapshot(
            frame: frame, window: CGRect(x: 10, y: 20, width: 360, height: 660),
            screen: CGSize(width: 1024, height: 768), landscape: true,
            clips: clips, visible: visible, outputVolume: volume
        )
    }

    func testPositionsInWindowAndExposureRelativeToCreative() throws {
        let clips = [CGRect(x: 0, y: 90, width: 400, height: 600), CGRect(x: 30, y: 0, width: 350, height: 700)]
        let snapshot = sample(clips: clips)
        let message = snapshot.message(sdkVersion: "1.0")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(message))
        XCTAssertEqual(message["x"] as? CGFloat, 0)
        XCTAssertEqual(message["y"] as? CGFloat, 60)
        XCTAssertEqual(message["maxWidth"] as? CGFloat, 360)
        XCTAssertEqual(message["screenWidth"] as? CGFloat, 1024)
        XCTAssertEqual(message["orientation"] as? String, "landscape")
        XCTAssertEqual(message["volume"] as? Double, 25)
        let relative = try XCTUnwrap(message["visibleRect"] as? [String: CGFloat])
        XCTAssertEqual(relative, ["x": 20, "y": 10, "width": 340, "height": 590])
        XCTAssertEqual(snapshot, sample(clips: clips))
        XCTAssertNotEqual(snapshot, sample())
    }

    func testHiddenClippedAndClosedNeverReportExposureOrVolume() {
        for message in [
            sample(visible: false).message(sdkVersion: "1.0"),
            sample(clips: [.zero]).message(sdkVersion: "1.0"),
            sample(clips: [frame.offsetBy(dx: 360, dy: 0)]).message(sdkVersion: "1.0"),
            sample().message(sdkVersion: "1.0", closed: true),
        ] {
            XCTAssertTrue(JSONSerialization.isValidJSONObject(message))
            XCTAssertEqual(message["visible"] as? Bool, false)
            XCTAssertTrue(message["visibleRect"] is NSNull)
            XCTAssertTrue(message["volume"] is NSNull)
            XCTAssertEqual(message["unload"] as? Bool, true)
            XCTAssertEqual(message["sdkVersion"] as? String, "1.0")
        }
        XCTAssertEqual(sample().message(sdkVersion: "1", closed: true)["closed"] as? Bool, true)
        XCTAssertTrue(sample(clips: [frame.offsetBy(dx: 359, dy: 0)]).visible)
    }

    func testUnknownOutputAndSilenceAreDifferent() {
        for invalid: Float? in [nil, .nan, -0.5, 2] {
            XCTAssertTrue(sample(volume: invalid).message(sdkVersion: "1")["volume"] is NSNull)
        }
        XCTAssertEqual(sample(volume: 0).message(sdkVersion: "1")["volume"] as? Double, 0)
        XCTAssertEqual(sample(volume: 1).message(sdkVersion: "1")["volume"] as? Double, 100)
    }
}
