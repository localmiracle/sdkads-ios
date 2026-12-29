import XCTest
@testable import SDKAdsCore

final class CodePlacementTests: XCTestCase {
    func testPlacementsAreCheckedLikeOnTheServer() throws {
        XCTAssertEqual(try CodePlacement.embedded("match_details_top").formats, ["Banner"])
        let trigger = try CodePlacement.trigger("after_match_close", formats: ["Rewarded", "Interstitial"])
        XCTAssertEqual(trigger.formats, ["Interstitial", "Rewarded"])
        XCTAssertEqual(trigger.fingerprint, "after_match_close|trigger|Interstitial,Rewarded")
        XCTAssertThrowsError(try CodePlacement.embedded("Top-1"))
        XCTAssertThrowsError(try CodePlacement.embedded("a"))
        XCTAssertThrowsError(try CodePlacement.embedded("top\n"))
        XCTAssertThrowsError(try CodePlacement.trigger("after_match", formats: []))
        XCTAssertThrowsError(try CodePlacement.create(key: "top", type: "embedded", formats: ["Rewarded"]))
        XCTAssertThrowsError(try CodePlacement.create(key: "top", type: "list", formats: ["Banner"]))
    }

    func testASlotSeenAgainAddsItsFormats() throws {
        let declared = try CodePlacement.trigger("after_match", formats: ["Interstitial"])
        let used = try CodePlacement.trigger("after_match", formats: ["Rewarded"])
        XCTAssertEqual(declared.merged(with: used).formats, ["Interstitial", "Rewarded"])
        // A different slot type under the same key keeps what was seen first.
        XCTAssertEqual(declared.merged(with: try CodePlacement.embedded("after_match")), declared)
    }

    func testAppVersionMustBeReadable() throws {
        XCTAssertEqual(CodePlacement.appVersion(" 2.4.1 (345) "), "2.4.1 (345)")
        XCTAssertNil(CodePlacement.appVersion(nil))
        XCTAssertNil(CodePlacement.appVersion(""))
        XCTAssertNil(CodePlacement.appVersion("2.4;beta"))
        let body = CodePlacement.body(platform: "ios", sdkVersion: "0.5.0", appVersion: "2.4", placements: [try CodePlacement.embedded("top_banner")])
        let placements = try XCTUnwrap(body["placements"] as? [[String: Any]])
        XCTAssertEqual(placements.first?["key"] as? String, "top_banner")
        XCTAssertEqual(placements.first?["formats"] as? [String], ["Banner"])
    }

    func testNewFormatsBelongToTheirSlotTypes() throws {
        XCTAssertEqual(try CodePlacement.embedded("top", formats: ["Native", "Banner", "MREC"]).formats, ["Banner", "MREC", "Native"])
        XCTAssertEqual(try CodePlacement.trigger("app_start", formats: ["AppOpen"]).formats, ["AppOpen"])
        XCTAssertThrowsError(try CodePlacement.embedded("top", formats: ["AppOpen"]))
    }

    func testFeedTakesEmbeddedFormats() throws {
        let feed = try CodePlacement.feed("match_feed", formats: ["Native", "Banner"])
        XCTAssertEqual(feed.type, "feed")
        XCTAssertEqual(feed.fingerprint, "match_feed|feed|Banner,Native")
        XCTAssertEqual(try CodePlacement.feed("match_feed").formats, ["Native"])
        XCTAssertThrowsError(try CodePlacement.feed("match_feed", formats: ["Interstitial"]))
        XCTAssertThrowsError(try CodePlacement.feed("match_feed", formats: []))
        // A feed and an embedded slot under one key stay what was seen first.
        XCTAssertEqual(feed.merged(with: try CodePlacement.embedded("match_feed", formats: ["MREC"])), feed)
    }

    func testSlotHeights() {
        XCTAssertEqual(BannerSlot.mrecHeight, 250)
        // 375 pt wide: image (375 - 24) / 1.91 = 183.7 pt, plus 136 pt of rows.
        XCTAssertEqual(BannerSlot.nativeHeight(width: 375), 319)
    }

    func testNativeHeightFollowsTheImageRatio() {
        // 360 pt wide: image (360 - 24) / (8 / 3) = 126 pt, plus 136 pt of rows.
        XCTAssertEqual(BannerSlot.nativeHeight(width: 360, imageRatio: BannerSlot.parseImageRatio(8.0 / 3)), 262)
        for value in [nil, 0, -2, 50, Double.nan] {
            XCTAssertEqual(BannerSlot.parseImageRatio(value), 1.91)
        }
    }
}
