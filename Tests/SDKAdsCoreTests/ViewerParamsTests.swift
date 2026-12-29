import XCTest
@testable import SDKAdsCore

final class ViewerParamsTests: XCTestCase {
    private func pairs(_ items: [(name: String, value: String)]) -> [String] {
        items.map { "\($0.name)=\($0.value)" }
    }

    func testConsentFromTheAppWins() {
        let refused = ConsentInput(gdpr: false, iabGdprApplies: 1, iabPurposeConsents: "1111111111")
        XCTAssertEqual(pairs(refused.queryParameters()), ["gdpr=1", "gdpr_consent=0"])
        XCTAssertFalse(refused.allowsAdvertisingId())
    }

    func testConsentFromTcfNeedsPurposesOneThreeAndFour() {
        XCTAssertTrue(ConsentInput(iabGdprApplies: 1, iabPurposeConsents: "1011000000").allowsAdvertisingId())
        XCTAssertFalse(ConsentInput(iabGdprApplies: 1, iabPurposeConsents: "1110000000").allowsAdvertisingId())
        XCTAssertFalse(ConsentInput(iabGdprApplies: 1, iabPurposeConsents: "10").allowsAdvertisingId())
        XCTAssertFalse(ConsentInput(iabGdprApplies: 1).allowsAdvertisingId())
        let outside = ConsentInput(iabGdprApplies: 0, iabPurposeConsents: "0000")
        XCTAssertTrue(outside.allowsAdvertisingId())
        XCTAssertEqual(pairs(outside.queryParameters()), ["gdpr=0"])
    }

    func testCcpaChildAndLgpd() {
        XCTAssertFalse(ConsentInput(iabUsPrivacy: "1yyn").allowsAdvertisingId())
        XCTAssertEqual(pairs(ConsentInput(iabUsPrivacy: "1yyn").queryParameters()), ["us_privacy=1YYN"])
        XCTAssertTrue(ConsentInput(ccpa: true, iabUsPrivacy: "1YYN").allowsAdvertisingId())
        // Nothing known: no advertising ID.
        XCTAssertFalse(ConsentInput().allowsAdvertisingId())
        XCTAssertTrue(ConsentInput(lgpd: true).allowsAdvertisingId())
        XCTAssertNil(ConsentInput(iabUsPrivacy: "bad").usPrivacy)
        XCTAssertFalse(ConsentInput(childDirected: true).allowsAdvertisingId())
        XCTAssertFalse(ConsentInput(lgpd: false).allowsAdvertisingId())
        XCTAssertEqual(pairs(ConsentInput(lgpd: true, childDirected: true).queryParameters()), ["coppa=1", "lgpd_consent=1"])
    }

    func testDeviceValues() {
        XCTAssertEqual(ViewerParams.language(languageCode: "pt", regionCode: "BR"), "pt-BR")
        XCTAssertEqual(ViewerParams.language(languageCode: "ru", regionCode: "419"), "ru")
        XCTAssertEqual(ViewerParams.osVersion("17.2"), "17.2")
        XCTAssertNil(ViewerParams.osVersion("iOS 17"))
        XCTAssertEqual(ViewerParams.utcOffsetMinutes(secondsFromGMT: -3 * 3600), -180)
        XCTAssertEqual(ViewerParams.deviceType(isPad: true), "tablet")
        XCTAssertNil(ViewerParams.advertisingId("00000000-0000-0000-0000-000000000000"))
        XCTAssertEqual(ViewerParams.advertisingId("38400000-8CF0-11BD-B23E-10B96E40000D"), "38400000-8cf0-11bd-b23e-10b96e40000d")
    }

    func testScreenContextDropsWhatTheServerWouldRefuse() {
        let context = ScreenContext(screen: "match", league: "BRA1", team: "Фламенго", live: true)
        XCTAssertEqual(pairs(context.queryParameters()), ["screen=match", "league=BRA1", "live=1"])
    }

    func testOwnParametersOfTheAppGoTogether() {
        let context = ScreenContext(parameters: ["level": " 12 ", "genre": "puzzle", "Mood": "calm", "name": "пазл", "league": "BRA1", "live": "false"])
        XCTAssertEqual(pairs(context.queryParameters()), ["league=BRA1", "live=0", "ctx=genre:puzzle,level:12"])
        XCTAssertEqual(pairs(ScreenContext(parameters: ["live": "yes", "a,b": "c", "a": "b,c"]).queryParameters()), [])
        var many = Dictionary(uniqueKeysWithValues: (1...20).map { ("key\($0)", "a") })
        many["league"] = "BRA1"
        let ctx = ScreenContext(parameters: many).queryParameters().first { $0.name == "ctx" }?.value
        XCTAssertEqual(ctx?.split(separator: ",").count, 9)
    }
}
