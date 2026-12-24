import XCTest
@testable import SDKAdsCore

final class FeedLayoutTests: XCTestCase {
    private func rows(_ layout: FeedLayout, _ count: Int) -> [String] {
        (0..<layout.numberOfRows(contentCount: count)).map { row in
            if let ordinal = layout.adOrdinal(row: row) { return "AD\(ordinal)" }
            return "c\(layout.contentIndex(row: row)!)"
        }
    }

    func testAdsGoAfterFirstThenEveryStep() {
        let layout = FeedLayout(first: 3, step: 8)
        let list = rows(layout, 20)
        XCTAssertEqual(Array(list.prefix(5)), ["c0", "c1", "c2", "AD0", "c3"])
        XCTAssertEqual(list[11], "c10")
        XCTAssertEqual(list[12], "AD1")
        XCTAssertEqual(list[13], "c11")
        XCTAssertEqual(list[21], "AD2")
        XCTAssertEqual(list.last, "c19")
        XCTAssertEqual(layout.numberOfRows(contentCount: 20), 23)
        XCTAssertEqual(layout.adCount(contentCount: 20), 3)
    }

    func testNoAdAfterTheLastItem() {
        let layout = FeedLayout(first: 3, step: 8)
        XCTAssertEqual(rows(layout, 3), ["c0", "c1", "c2"])
        XCTAssertEqual(rows(layout, 4), ["c0", "c1", "c2", "AD0", "c3"])
        XCTAssertEqual(layout.numberOfRows(contentCount: 11), 12)
        XCTAssertEqual(layout.numberOfRows(contentCount: 12), 14)
        XCTAssertEqual(layout.numberOfRows(contentCount: 0), 0)
        XCTAssertEqual(layout.numberOfRows(contentCount: -5), 0)
        XCTAssertEqual(rows(FeedLayout(first: 1, step: 1), 3), ["c0", "AD0", "c1", "AD1", "c2"])
    }

    func testRowsAndItemsMapBothWays() {
        let layout = FeedLayout(first: 2, step: 3)
        for row in 0..<layout.numberOfRows(contentCount: 50) {
            if let index = layout.contentIndex(row: row) {
                XCTAssertFalse(layout.isAd(row: row))
                XCTAssertEqual(layout.row(contentIndex: index), row)
            } else {
                let ordinal = try! XCTUnwrap(layout.adOrdinal(row: row))
                XCTAssertEqual(layout.row(adOrdinal: ordinal), row)
            }
        }
        XCTAssertNil(layout.contentIndex(row: -1))
        XCTAssertNil(layout.row(contentIndex: -1))
        XCTAssertNil(layout.row(adOrdinal: -1))
    }

    func testInvalidValuesMeanNoAds() {
        for layout in [FeedLayout(first: 0, step: 8), FeedLayout(first: 3, step: 0), FeedLayout(first: -1, step: -1), FeedLayout.empty] {
            XCTAssertFalse(layout.hasAds)
            XCTAssertEqual(layout.numberOfRows(contentCount: 30), 30)
            XCTAssertFalse(layout.isAd(row: 3))
            XCTAssertEqual(layout.contentIndex(row: 7), 7)
            XCTAssertEqual(layout.row(contentIndex: 7), 7)
            XCTAssertNil(layout.row(adOrdinal: 0))
        }
    }

    func testServerAnswer() {
        let ok = FeedLayout.parse(Data(#"{"first": 3, "step": 8, "format": "MREC"}"#.utf8))
        XCTAssertEqual(ok, FeedLayout(first: 3, step: 8, format: "MREC"))
        XCTAssertNil(FeedLayout.parse(Data(#"{"first": 0, "step": 8, "format": "Native"}"#.utf8)))
        XCTAssertNil(FeedLayout.parse(Data(#"{"first": 3, "step": 501, "format": "Native"}"#.utf8)))
        XCTAssertNil(FeedLayout.parse(Data(#"{"first": 3.5, "step": 8, "format": "Native"}"#.utf8)))
        XCTAssertNil(FeedLayout.parse(Data(#"{"first": true, "step": 8, "format": "Native"}"#.utf8)))
        XCTAssertNil(FeedLayout.parse(Data(#"{"first": "3", "step": 8, "format": "Native"}"#.utf8)))
        XCTAssertNil(FeedLayout.parse(Data(#"{"first": 3, "step": 8, "format": "Interstitial"}"#.utf8)))
        XCTAssertNil(FeedLayout.parse(Data(#"{"first": 3, "step": 8}"#.utf8)))
        XCTAssertNil(FeedLayout.parse(Data("not json".utf8)))
    }
}

final class FullscreenGuardTests: XCTestCase {
    private func refusal(_ format: String?, now: TimeInterval = 100, firstActiveAt: TimeInterval? = 50, onScreen: Bool = true, focused: Bool = true, showing: Bool = false) -> FullscreenRefusal? {
        FullscreenGuard.refusal(format: format, now: now, firstActiveAt: firstActiveAt, onScreen: onScreen, focused: focused, anotherAdShowing: showing)
    }

    func testAnExpectedInterstitialIsShown() {
        XCTAssertNil(refusal("Interstitial"))
        XCTAssertNil(refusal("Interstitial", now: 60, firstActiveAt: 50))
    }

    func testInterstitialWaitsTenSecondsAfterTheAppBecameActive() {
        XCTAssertEqual(refusal("Interstitial", now: 59.9, firstActiveAt: 50), .tooSoonAfterStart)
        XCTAssertEqual(refusal("Interstitial", firstActiveAt: nil), .tooSoonAfterStart)
        // App open is meant for the start, rewarded is asked for by the user.
        XCTAssertNil(refusal("AppOpen", now: 51, firstActiveAt: 50))
        XCTAssertNil(refusal("Rewarded", firstActiveAt: nil))
        // A trigger point before the server named its format: checked again once it has.
        XCTAssertNil(refusal(nil, firstActiveAt: nil))
    }

    func testTheScreenMustBeFreeForEveryFormat() {
        for format in ["Interstitial", "Rewarded", "AppOpen", nil] {
            XCTAssertEqual(refusal(format, onScreen: false), .notOnScreen)
            XCTAssertEqual(refusal(format, focused: false), .screenBusy)
            XCTAssertEqual(refusal(format, showing: true), .anotherAdShowing)
        }
    }
}

final class TriggerSlotTests: XCTestCase {
    func testFormatHeader() {
        XCTAssertEqual(TriggerSlot.adFormat("Interstitial"), "Interstitial")
        XCTAssertEqual(TriggerSlot.adFormat(" appopen "), "AppOpen")
        XCTAssertEqual(TriggerSlot.adFormat("MREC"), "MREC")
        XCTAssertNil(TriggerSlot.adFormat(nil))
        XCTAssertNil(TriggerSlot.adFormat(""))
        XCTAssertNil(TriggerSlot.adFormat("Video"))
    }

    func testRequestFormatPrefersWhatTheServerSaidLast() {
        XCTAssertEqual(TriggerSlot.requestFormat(remembered: "AppOpen", declared: ["Interstitial"]).format, "AppOpen")
        XCTAssertEqual(TriggerSlot.requestFormat(remembered: nil, declared: ["Rewarded"]).format, "Rewarded")
        // A rewarded or embedded placement is kept, so the trigger shows nothing without asking.
        XCTAssertEqual(TriggerSlot.requestFormat(remembered: "Banner", rememberedAge: 60, declared: ["AppOpen"]).format, "Banner")
        XCTAssertEqual(TriggerSlot.requestFormat(remembered: "Rewarded", rememberedAge: 0, declared: []).format, "Rewarded")
        // Until that answer is old: then one request checks whether the admin changed the format.
        XCTAssertEqual(TriggerSlot.requestFormat(remembered: "Rewarded", rememberedAge: 3600, declared: ["AppOpen"]).format, "AppOpen")
        XCTAssertEqual(TriggerSlot.requestFormat(remembered: "Rewarded", rememberedAge: nil, declared: []).format, "Interstitial")
        XCTAssertEqual(TriggerSlot.requestFormat(remembered: "Rewarded", rememberedAge: -5, declared: []).format, "Interstitial")
        // A format a trigger shows is used whatever its age.
        XCTAssertEqual(TriggerSlot.requestFormat(remembered: "AppOpen", rememberedAge: 86_400, declared: []).format, "AppOpen")
        let unknown = TriggerSlot.requestFormat(remembered: nil, declared: ["Interstitial", "Rewarded"])
        XCTAssertEqual(unknown.format, "Interstitial")
        XCTAssertFalse(unknown.known)
        XCTAssertFalse(TriggerSlot.requestFormat(remembered: nil, declared: []).known)
        XCTAssertTrue(TriggerSlot.requestFormat(remembered: "Interstitial", declared: []).known)
    }

    func testATriggerShowsOnlyInterstitialAndAppOpen() {
        XCTAssertEqual(TriggerSlot.houseFormat(answered: "AppOpen", requested: "Interstitial"), "AppOpen")
        XCTAssertEqual(TriggerSlot.houseFormat(answered: nil, requested: "Interstitial"), "Interstitial")
        XCTAssertNil(TriggerSlot.houseFormat(answered: "Rewarded", requested: "Interstitial"))
        XCTAssertNil(TriggerSlot.houseFormat(answered: nil, requested: "Rewarded"))
        XCTAssertNil(TriggerSlot.houseFormat(answered: "Banner", requested: "Interstitial"))
    }

    func testOnlyInterstitialAndAppOpenAreShowable() {
        XCTAssertTrue(TriggerSlot.showable("Interstitial"))
        XCTAssertTrue(TriggerSlot.showable("AppOpen"))
        XCTAssertFalse(TriggerSlot.showable("Rewarded"))
        XCTAssertFalse(TriggerSlot.showable("Banner"))
        XCTAssertEqual(TriggerSlot.triggerQuery.0, "trigger")
        XCTAssertEqual(TriggerSlot.triggerQuery.1, "1")
    }

    func testNetworkNeverGetsARewardedOrEmbeddedSlot() {
        XCTAssertEqual(TriggerSlot.networkFormat(answered: nil, requested: "Interstitial"), "Interstitial")
        XCTAssertEqual(TriggerSlot.networkFormat(answered: "AppOpen", requested: "Interstitial"), "AppOpen")
        XCTAssertNil(TriggerSlot.networkFormat(answered: "Rewarded", requested: "Interstitial"))
        XCTAssertNil(TriggerSlot.networkFormat(answered: "Native", requested: "Interstitial"))
        XCTAssertNil(TriggerSlot.networkFormat(answered: nil, requested: "Rewarded"))
    }
}

final class PreloadTests: XCTestCase {
    private func url(_ json: String, status: Int = 200) -> URL? {
        PreloadAnswer.creative(statusCode: status, body: Data(json.utf8))?.url
    }

    func testOnlyAnHttpsCreativeIsFetched() {
        let ok = url(#"{"format": "Interstitial", "creative_type": "video", "creative_url": "https://cdn.example.com/a.mp4"}"#)
        XCTAssertEqual(ok?.absoluteString, "https://cdn.example.com/a.mp4")
        XCTAssertNotNil(url(#"{"creative_type": "gif", "creative_url": "https://cdn.example.com/a.gif"}"#))
        XCTAssertNil(url(#"{"creative_type": "image", "creative_url": "http://cdn.example.com/a.png"}"#))
        XCTAssertNil(url(#"{"creative_type": "image", "creative_url": "https://user:pw@cdn.example.com/a.png"}"#))
        XCTAssertNil(url(#"{"creative_type": "html", "creative_url": "https://cdn.example.com/a.html"}"#))
        XCTAssertNil(url(#"{"creative_type": "image"}"#))
        XCTAssertNil(url(#"{"creative_type": "image", "creative_url": "https://cdn.example.com/a.png"}"#, status: 204))
        XCTAssertNil(url("", status: 204))
    }

    func testOnePreloadAtATimeAndOncePerMinute() {
        var throttle = PreloadThrottle()
        XCTAssertTrue(throttle.begin("after_match", now: 100))
        XCTAssertFalse(throttle.begin("after_match", now: 101))
        XCTAssertTrue(throttle.begin("level_end", now: 101))
        throttle.finish("after_match")
        XCTAssertFalse(throttle.begin("after_match", now: 159))
        XCTAssertTrue(throttle.begin("after_match", now: 160))
    }
}
