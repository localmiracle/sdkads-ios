import XCTest
@testable import SDKAdsCore

final class AdRevenueTests: XCTestCase {
    func testHouseRevenueFromTheAnswer() {
        XCTAssertEqual(HouseRevenue.parse(["value": 0.0025, "currency": "usd", "precision": "publisher_defined"]),
                       HouseRevenue(value: 0.0025, currency: "USD", precision: "publisher_defined"))
        XCTAssertEqual(HouseRevenue.parse(["value": 1]), HouseRevenue(value: 1, currency: "USD", precision: "undefined"))
        XCTAssertEqual(HouseRevenue.parse(["value": 0.5, "currency": "EUR", "precision": "Bad Value"]),
                       HouseRevenue(value: 0.5, currency: "EUR", precision: "undefined"))
        XCTAssertEqual(HouseRevenue.parse(["value": 10, "currency": NSNull()]), HouseRevenue(value: 10, currency: "USD", precision: "undefined"))
    }

    func testMissingOrMalformedRevenueIsZero() {
        XCTAssertEqual(HouseRevenue.parse(nil), .unknown)
        XCTAssertEqual(HouseRevenue.parse("0.1"), .unknown)
        XCTAssertEqual(HouseRevenue.parse(["value": "0.1"]), .unknown)
        XCTAssertEqual(HouseRevenue.parse(["value": -1]), .unknown)
        XCTAssertEqual(HouseRevenue.parse(["value": Double.infinity]), .unknown)
        XCTAssertEqual(HouseRevenue.parse(["value": true]), .unknown)
        XCTAssertEqual(HouseRevenue.parse(["value": 10.01]), .unknown)
        XCTAssertEqual(HouseRevenue.parse(["value": 0.5, "currency": "dollars", "precision": "publisher_defined"]), .unknown)
        XCTAssertEqual(HouseRevenue.parse(["value": 0.5, "currency": ""]), .unknown)
        XCTAssertEqual(HouseRevenue.parse(["value": 0.5, "currency": 840]), .unknown)
        XCTAssertEqual(HouseRevenue.unknown, HouseRevenue(value: 0, currency: "USD", precision: "undefined"))
    }

    func testParameters() {
        let ours = FirebaseAdImpression.parameters(platform: "SDK Ads", source: "SDK Ads", format: "AppOpen", placement: "app_start", value: 0.0025, currency: "usd")
        XCTAssertEqual(ours["ad_platform"] as? String, "SDK Ads")
        XCTAssertEqual(ours["ad_source"] as? String, "SDK Ads")
        XCTAssertEqual(ours["ad_format"] as? String, "app_open")
        XCTAssertEqual(ours["ad_unit_name"] as? String, "app_start")
        XCTAssertEqual(ours["value"] as? Double, 0.0025)
        XCTAssertEqual(ours["currency"] as? String, "USD")
        XCTAssertEqual(Set(ours.keys), ["ad_platform", "ad_source", "ad_format", "ad_unit_name", "value", "currency"])

        let network = FirebaseAdImpression.parameters(platform: "Appodeal", source: String(repeating: "n", count: 150), format: nil, placement: "after_match", value: 0.01, currency: "USD")
        XCTAssertNil(network["ad_format"])
        XCTAssertEqual((network["ad_source"] as? String)?.count, 100)
        XCTAssertNil(FirebaseAdImpression.parameters(platform: "x", source: "x", format: "Video", placement: "p", value: 0, currency: "USD")["ad_format"])
        XCTAssertEqual(FirebaseAdImpression.adFormat("MREC"), "mrec")
        XCTAssertEqual(FirebaseAdImpression.adFormat("Banner"), "banner")
        XCTAssertEqual(FirebaseAdImpression.adFormat("Rewarded"), "rewarded")
    }

    func testNetworkSourceIsTheNameAsPassed() {
        XCTAssertEqual(FirebaseAdImpression.networkSource("  AdMob Bidding \n"), "AdMob Bidding")
        XCTAssertEqual(FirebaseAdImpression.networkSource("Meta (FAN)"), "Meta (FAN)")
        XCTAssertEqual(FirebaseAdImpression.networkSource(nil), "Appodeal")
        XCTAssertEqual(FirebaseAdImpression.networkSource("   "), "Appodeal")
        XCTAssertEqual(FirebaseAdImpression.networkSource(String(repeating: "N", count: 150)).count, 100)
    }

    func testEachKeyIsLoggedOnceAmongTheRecentOnes() {
        let keys = RecentKeys(capacity: 3)
        XCTAssertTrue(keys.insert("a"))
        XCTAssertFalse(keys.insert("a"))
        XCTAssertTrue(keys.insert("b"))
        XCTAssertTrue(keys.insert("c"))
        XCTAssertTrue(keys.insert("d"))
        // "a" fell out of the last three.
        XCTAssertTrue(keys.insert("a"))
        XCTAssertFalse(keys.insert("d"))
    }

    func testRecentKeysFromManyThreads() {
        let keys = RecentKeys(capacity: 10_000)
        let lock = NSLock()
        var fresh = 0
        DispatchQueue.concurrentPerform(iterations: 2000) { index in
            if keys.insert("k\(index % 500)") {
                lock.lock()
                fresh += 1
                lock.unlock()
            }
        }
        XCTAssertEqual(fresh, 500)
    }
}
