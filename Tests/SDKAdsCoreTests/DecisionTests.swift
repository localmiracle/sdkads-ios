import Foundation
import XCTest
@testable import SDKAdsCore

final class DeliveryDecisionTests: XCTestCase {
    func testOkResponseIsHouse() {
        XCTAssertEqual(.house, DeliveryDecision.fromResponse(statusCode: 200, decisionHeader: "house"))
        XCTAssertEqual(.house, DeliveryDecision.fromResponse(statusCode: 200, decisionHeader: nil))
    }

    func testOnlyExplicitNoneSuppressesTheSlot() {
        XCTAssertEqual(.none, DeliveryDecision.fromResponse(statusCode: 204, decisionHeader: "none"))
        XCTAssertEqual(.none, DeliveryDecision.fromResponse(statusCode: 204, decisionHeader: " None "))
        XCTAssertEqual(.network, DeliveryDecision.fromResponse(statusCode: 204, decisionHeader: "network"))
    }

    func testOldServersAndErrorsFallBackToTheNetwork() {
        XCTAssertEqual(.network, DeliveryDecision.fromResponse(statusCode: 204, decisionHeader: nil))
        XCTAssertEqual(.network, DeliveryDecision.fromResponse(statusCode: 204, decisionHeader: "something-new"))
        XCTAssertEqual(.network, DeliveryDecision.fromResponse(statusCode: 403, decisionHeader: nil))
        XCTAssertEqual(.network, DeliveryDecision.fromResponse(statusCode: 500, decisionHeader: "none"))
        XCTAssertEqual(.network, DeliveryDecision.fromResponse(statusCode: 503, decisionHeader: nil))
    }

    func testRefreshIsTakenOnlyWithinTheAdminBounds() {
        XCTAssertEqual(DeliveryDecision.refreshSeconds("30"), 30)
        XCTAssertEqual(DeliveryDecision.refreshSeconds(" 10 "), 10)
        XCTAssertEqual(DeliveryDecision.refreshSeconds("600"), 600)
        XCTAssertNil(DeliveryDecision.refreshSeconds(nil))
        XCTAssertNil(DeliveryDecision.refreshSeconds("9"))
        XCTAssertNil(DeliveryDecision.refreshSeconds("601"))
        XCTAssertNil(DeliveryDecision.refreshSeconds("abc"))
    }

    func testNetworkTokenMustLookLikeOurToken() {
        XCTAssertEqual("eyJhIjoxfQ.c2ln-_", DeliveryDecision.networkToken(" eyJhIjoxfQ.c2ln-_ "))
        XCTAssertNil(DeliveryDecision.networkToken(nil))
        XCTAssertNil(DeliveryDecision.networkToken(""))
        XCTAssertNil(DeliveryDecision.networkToken("abc def"))
        XCTAssertNil(DeliveryDecision.networkToken("a\"b"))
        XCTAssertNil(DeliveryDecision.networkToken("ab\ncd"))
        XCTAssertNil(DeliveryDecision.networkToken(String(repeating: "a", count: 2049)))
    }
}

final class UnavailableNetworkTests: XCTestCase {
    func testNetworkDecisionBecomesNoneWithoutTheNetwork() {
        XCTAssertEqual(.none, DeliveryDecision.fromResponse(statusCode: 204, decisionHeader: "network", networkAvailable: false))
        XCTAssertEqual(.none, DeliveryDecision.fromResponse(statusCode: 503, decisionHeader: nil, networkAvailable: false))
        XCTAssertEqual(.network, DeliveryDecision.fromResponse(statusCode: 204, decisionHeader: "network", networkAvailable: true))
    }

    func testHouseAndNoneDoNotDependOnTheNetwork() {
        XCTAssertEqual(.house, DeliveryDecision.fromResponse(statusCode: 200, decisionHeader: "house", networkAvailable: false))
        XCTAssertEqual(.none, DeliveryDecision.fromResponse(statusCode: 204, decisionHeader: "none", networkAvailable: true))
    }

    func testFallbackGoesToTheNetworkOnlyIfItCanShow() {
        XCTAssertEqual(.network, DeliveryDecision.fallback(networkAvailable: true))
        XCTAssertEqual(.none, DeliveryDecision.fallback(networkAvailable: false))
    }
}

final class PilotGroupTests: XCTestCase {
    func testAcceptsWhatTheServerAccepts() {
        XCTAssertEqual("sdk", PilotGroup.normalize("sdk"))
        XCTAssertEqual("control_2", PilotGroup.normalize(" control_2 "))
        XCTAssertEqual(String(repeating: "a", count: 32), PilotGroup.normalize(String(repeating: "a", count: 32)))
    }

    func testRejectsEverythingElse() {
        for raw in [nil, "", "SDK", "sdk-group", "sdk&x=1", String(repeating: "a", count: 33)] as [String?] {
            XCTAssertNil(PilotGroup.normalize(raw), raw ?? "nil")
        }
    }
}

final class NetworkOfferTests: XCTestCase {
    private func parameters(_ offer: NetworkOffer) -> [String] {
        offer.queryParameters().map { "\($0.name)=\($0.value)" }
    }

    func testSendsTheReadyAdAndItsPredictedPrice() {
        XCTAssertEqual(["network_loaded=1", "network_ecpm=1.2000"], parameters(.ready(loaded: true, predictedEcpm: 1.2)))
        XCTAssertEqual(["network_loaded=1", "network_ecpm=0.9500"], parameters(.ready(loaded: true, predictedEcpm: 0.95)))
        XCTAssertEqual(["network_loaded=1", "network_ecpm=0.0000"], parameters(.ready(loaded: true, predictedEcpm: 0)))
    }

    func testNoReadyAdSendsNoPrice() {
        XCTAssertEqual(["network_loaded=0"], parameters(.ready(loaded: false, predictedEcpm: 3)))
        XCTAssertNil(NetworkOffer.ready(loaded: false, predictedEcpm: 3).ecpm)
    }

    func testUnknownStateSendsNothingLikeOlderSdks() {
        XCTAssertEqual([], parameters(.ready(loaded: nil, predictedEcpm: 1)))
    }

    func testDropsAPriceTheServerWouldRefuse() {
        for broken in [-0.01, 1000.01, Double.nan, Double.infinity] {
            let offer = NetworkOffer.ready(loaded: true, predictedEcpm: broken)
            XCTAssertNil(offer.ecpm, "\(broken)")
            XCTAssertEqual(["network_loaded=1"], parameters(offer))
        }
        XCTAssertEqual(["network_loaded=1", "network_ecpm=1000.0000"], parameters(.ready(loaded: true, predictedEcpm: 1000)))
    }

    func testUnavailableNetworkAndFallback() {
        XCTAssertEqual(["network_available=0"], parameters(.unavailable()))
        XCTAssertEqual(["network_available=0", "network_fallback=1"], parameters(.afterNetworkNoFill()))
    }
}

final class NetworkImpressionTests: XCTestCase {
    private func create(
        placement: String = "banner_main",
        token: String? = nil,
        group: String? = "control",
        revenue: Double = 0.0123,
        currency: String = "USD",
        precision: String? = "exact",
        networkName: String? = nil,
        demandSource: String? = nil
    ) throws -> NetworkImpression {
        try NetworkImpression.create(
            eventId: "3f2a6c1e-0d4b-4c7e-9a51-2b8d7e6f1a90",
            placement: placement,
            deliveryToken: token,
            pilotGroup: group,
            revenue: revenue,
            currency: currency,
            precision: precision,
            networkName: networkName,
            demandSource: demandSource
        )
    }

    func testWithoutTokenSendsPlacementAndGroup() throws {
        let fields = try create().fields()
        XCTAssertEqual(Set(fields.keys), ["event_id", "placement", "pilot_group", "revenue", "currency", "revenue_precision"])
        XCTAssertEqual("3f2a6c1e-0d4b-4c7e-9a51-2b8d7e6f1a90", fields["event_id"] as? String)
        XCTAssertEqual("banner_main", fields["placement"] as? String)
        XCTAssertEqual("control", fields["pilot_group"] as? String)
        XCTAssertEqual(0.0123, fields["revenue"] as? Double)
        XCTAssertEqual("USD", fields["currency"] as? String)
        XCTAssertEqual("exact", fields["revenue_precision"] as? String)
        let direct = try NetworkImpression.create(eventId: "3f2a6c1e-0d4b", placement: "banner_main", deliveryToken: nil, pilotGroup: nil,
                                                  revenue: 0.01, currency: "USD", precision: nil, network: .admob)
        XCTAssertEqual("admob", direct.fields()["network"] as? String)
    }

    func testWithTokenSendsTheToken() throws {
        let fields = try create(token: "eyJhIjoxfQ.c2ln", group: nil).fields()
        XCTAssertEqual("eyJhIjoxfQ.c2ln", fields["delivery_token"] as? String)
        XCTAssertNil(fields["pilot_group"])
    }

    func testNormalizesCurrencyAndPrecision() throws {
        let impression = try create(currency: " usd ", precision: "Publisher_Defined")
        XCTAssertEqual("USD", impression.currency)
        XCTAssertEqual("publisher_defined", impression.precision)
        XCTAssertNil(try create(precision: "very-exact!").precision)
        XCTAssertNil(try create(group: "Bad Group").pilotGroup)
    }

    func testRejectsReportsTheServerWouldRefuse() {
        XCTAssertThrowsError(try create(revenue: -0.01))
        XCTAssertThrowsError(try create(revenue: 10.01))
        XCTAssertThrowsError(try create(revenue: .nan))
        XCTAssertThrowsError(try create(revenue: .infinity))
        XCTAssertThrowsError(try create(currency: "EUR"))
        XCTAssertThrowsError(try create(placement: ""))
        XCTAssertThrowsError(try create(placement: "Banner Main"))
        XCTAssertThrowsError(try NetworkImpression.create(
            eventId: "short", placement: "banner_main", deliveryToken: nil, pilotGroup: nil, revenue: 0.01, currency: "USD", precision: nil
        ))
    }

    func testSendsTheWinningNetworkAndDemandSource() throws {
        let fields = try create(networkName: " Unity  Ads ", demandSource: "mintegral:bidding/v2").fields()
        XCTAssertEqual("unity ads", fields["network_name"] as? String)
        XCTAssertEqual("mintegral:bidding/v2", fields["demand_source"] as? String)
        let plain = try create().fields()
        XCTAssertNil(plain["network_name"])
        XCTAssertNil(plain["demand_source"])
    }

    func testDropsALabelTheServerWouldRefuseButKeepsTheRevenue() throws {
        for bad in ["", "   ", "unity<script>", "_unity", String(repeating: "x", count: 49)] {
            let impression = try create(networkName: bad)
            XCTAssertNil(impression.networkName, bad)
            XCTAssertEqual(0.0123, impression.revenue)
        }
        XCTAssertNil(try create(demandSource: "source\u{0}x").demandSource)
        XCTAssertNil(try create(demandSource: String(repeating: "d", count: 65)).demandSource)
        XCTAssertEqual(String(repeating: "d", count: 64), try create(demandSource: String(repeating: "d", count: 64)).demandSource)
    }

    func testZeroAndMaximumRevenueAreAccepted() throws {
        XCTAssertEqual(0, try create(revenue: 0).revenue)
        XCTAssertEqual(10, try create(revenue: 10).revenue)
    }
}

final class NetworkTokensTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testKeepsTheLatestTokenPerPlacement() {
        let tokens = NetworkTokens(maxAge: 1)
        tokens.record(placement: "banner_main", token: "first", now: start)
        tokens.record(placement: "banner_main", token: "second", now: start + 0.01)
        tokens.record(placement: "inter_level", token: "other", now: start + 0.01)
        XCTAssertEqual("second", tokens.current(placement: "banner_main", now: start + 0.02))
        XCTAssertEqual("other", tokens.current(placement: "inter_level", now: start + 0.02))
        XCTAssertNil(tokens.current(placement: "rewarded_bonus", now: start + 0.02))
    }

    func testNetworkDecisionWithoutTokenForgetsTheOldOne() {
        let tokens = NetworkTokens(maxAge: 1)
        tokens.record(placement: "banner_main", token: "old", now: start)
        tokens.record(placement: "banner_main", token: nil, now: start + 0.005)
        XCTAssertNil(tokens.current(placement: "banner_main", now: start + 0.006))
    }

    func testExpiresBeforeTheServerStopsAcceptingIt() {
        let tokens = NetworkTokens(maxAge: 1)
        tokens.record(placement: "banner_main", token: "token", now: start)
        XCTAssertEqual("token", tokens.current(placement: "banner_main", now: start + 0.999))
        XCTAssertNil(tokens.current(placement: "banner_main", now: start + 1))
        XCTAssertEqual(23 * 60 * 60, NetworkTokens.defaultMaxAge)
    }
}

final class SdkStatusTests: XCTestCase {
    func testNetworksAreNormalizedAndInvalidValuesDropped() throws {
        let status = try SdkStatus.create(
            sdkVersion: "0.5.0", appodealPresent: true, appodealVersion: " 4.4.3 ",
            appodealNetworks: ["IAB", "bidmachine", "iab", "ad mob", "", String(repeating: "x", count: 49)]
        )
        XCTAssertEqual("4.4.3", status.appodealVersion)
        XCTAssertEqual(["bidmachine", "iab"], status.appodealNetworks)
        XCTAssertEqual(["bidmachine", "iab"], status.fields()["appodeal_networks"] as? [String])
        XCTAssertEqual("ios", status.fields()["platform"] as? String)
        XCTAssertNil(try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: true, appodealVersion: "4.4.3; x", appodealNetworks: []).appodealVersion)
    }

    func testWithoutAppodealNoDetailsAreSent() throws {
        let status = try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: false, appodealVersion: "4.4.3", appodealNetworks: ["admob"])
        XCTAssertNil(status.appodealVersion)
        XCTAssertEqual([], status.appodealNetworks)
        XCTAssertEqual(false, status.fields()["appodeal_present"] as? Bool)
        XCTAssertNil(status.fields()["appodeal_initialized"])
        // The networks asked directly do not depend on Appodeal.
        XCTAssertEqual([], status.fields()["adapters"] as? [String])
        let admob = try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: false, appodealVersion: nil, appodealNetworks: [], adapters: ["admob"])
        XCTAssertEqual(["admob"], admob.fields()["adapters"] as? [String])
        XCTAssertNotEqual(admob.fingerprint(), status.fingerprint())
    }

    func testBeforeAppodealInitializesNoNetworksAreSent() throws {
        let early = try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: true, appodealVersion: "4.4.3", appodealNetworks: ["admob"], appodealInitialized: false)
        XCTAssertEqual([], early.appodealNetworks)
        XCTAssertEqual(false, early.fields()["appodeal_initialized"] as? Bool)
        let ready = try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: true, appodealVersion: "4.4.3", appodealNetworks: ["admob"])
        XCTAssertEqual(true, ready.fields()["appodeal_initialized"] as? Bool)
        XCTAssertNotEqual(early.fingerprint(), ready.fingerprint())
    }

    func testNetworkListIsCapped() throws {
        let status = try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: true, appodealVersion: nil, appodealNetworks: (1...100).map { "n\($0)" })
        XCTAssertEqual(SdkStatus.maxNetworks, status.appodealNetworks.count)
    }

    func testFingerprintChangesWithTheStatus() throws {
        let one = try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: true, appodealVersion: "4.4.3", appodealNetworks: ["admob"])
        XCTAssertEqual(one.fingerprint(), try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: true, appodealVersion: "4.4.3", appodealNetworks: ["ADMOB"]).fingerprint())
        XCTAssertNotEqual(one.fingerprint(), try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: true, appodealVersion: "4.4.3", appodealNetworks: ["admob", "iab"]).fingerprint())
        XCTAssertThrowsError(try SdkStatus.create(sdkVersion: "latest", appodealPresent: true, appodealVersion: nil, appodealNetworks: []))
    }

    func testTheBodyIsValidJson() throws {
        let status = try SdkStatus.create(sdkVersion: "0.5.0", appodealPresent: true, appodealVersion: "4.4.3", appodealNetworks: ["admob"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(status.fields()))
        XCTAssertTrue(JSONSerialization.isValidJSONObject(try NetworkImpression.create(
            eventId: "3f2a6c1e-0d4b-4c7e-9a51-2b8d7e6f1a90", placement: "banner_main", deliveryToken: nil, pilotGroup: nil,
            revenue: 0.01, currency: "USD", precision: nil
        ).fields()))
    }
}
