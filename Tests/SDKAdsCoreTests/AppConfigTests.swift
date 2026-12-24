import CryptoKit
import XCTest
@testable import SDKAdsCore

/// Signs config payloads like the server, with a fresh key.
private struct TestSigner {
    let key = Curve25519.Signing.PrivateKey()

    var publicKey: String {
        key.publicKey.rawRepresentation.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    func envelope(_ payload: [String: Any], domain: Data = AppConfigVerifier.domain) -> Data {
        func url(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let raw = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        let signature = (try? key.signature(for: domain + raw)) ?? Data()
        return (try? JSONSerialization.data(withJSONObject: ["cfg": url(raw), "sig": url(signature), "alg": "Ed25519"])) ?? Data()
    }
}

final class AppConfigTests: XCTestCase {
    // The shared test vector of the server (backend/app/app_config.py), also used by Android.
    private let publicKey = "RbT9iGCjlkKqha1D_mdEs8d2SQv25j6UEQVsv5xZuvo"
    private let cfg = "eyJhZEZyZWVQcmVtaXVtIjp0cnVlLCJkcmFmdCI6ZmFsc2UsImtpbGwiOmZhbHNlLCJuZXR3b3JrIjp0cnVlLCJwaWQiOiJhcHBfdGVzdHZlYzEiLCJwbGFjZW1lbnRzIjp7ImxldmVsX2VuZCI6eyJldmVyeU4iOjMsImZvcm1hdCI6IkludGVyc3RpdGlhbCIsIm9uIjp0cnVlfSwibWFpbl9iYW5uZXIiOnsiZm9ybWF0IjoiQmFubmVyIiwib24iOnRydWUsInJlZnJlc2giOjMwfSwibmV3c19mZWVkIjp7ImZlZWRGaXJzdCI6MywiZmVlZFN0ZXAiOjUsImZvcm1hdCI6IkJhbm5lciIsIm9uIjpmYWxzZX19LCJ0dGwiOjkwMCwidHlwIjoiY29uZmlnIiwidiI6MSwidmVyc2lvbiI6M30"
    private let sig = "5a-jsAn9B2B46AbSfm0z0O-PkJv0049mIlIjqqvazz0BlzZUyGj-paF7AEF-k3AkpoAR540f0Y0ydSkKCo3SAg"

    private func envelope(cfg: String? = nil, sig: String? = nil, alg: String = "Ed25519") -> Data {
        let object: [String: Any] = ["cfg": cfg ?? self.cfg, "sig": sig ?? self.sig, "alg": alg]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private func verify(_ data: Data, pid: String? = "app_testvec1") throws -> AppConfig {
        try AppConfigVerifier.verify(envelope: data, publicKey: publicKey, expectedPid: pid)
    }

    func testTheVectorVerifies() throws {
        let config = try verify(envelope())
        XCTAssertEqual(config.pid, "app_testvec1")
        XCTAssertEqual(config.version, 3)
        XCTAssertFalse(config.draft)
        XCTAssertFalse(config.kill)
        XCTAssertEqual(config.ttl, 900)
        XCTAssertTrue(config.network)
        XCTAssertTrue(config.adFreePremium)
        XCTAssertEqual(config.placements["main_banner"], PlacementConfig(format: "Banner", on: true, refresh: 30))
        XCTAssertEqual(config.placements["level_end"], PlacementConfig(format: "Interstitial", on: true, everyN: 3))
        XCTAssertEqual(config.placements["news_feed"], PlacementConfig(format: "Banner", on: false, feedFirst: 3, feedStep: 5))
        // The pid is checked later when the session is not known yet.
        XCTAssertEqual(try verify(envelope(), pid: nil).version, 3)
    }

    func testTamperedDocumentsAreRefused() throws {
        var raw = try XCTUnwrap(Data(base64Encoded: base64(cfg)))
        raw[raw.count - 2] ^= 0x01
        XCTAssertThrowsError(try verify(envelope(cfg: base64url(raw))))
        var signature = try XCTUnwrap(Data(base64Encoded: base64(sig)))
        signature[0] ^= 0x01
        XCTAssertThrowsError(try verify(envelope(sig: base64url(signature))))
        XCTAssertThrowsError(try verify(envelope(alg: "HS256")))
        XCTAssertThrowsError(try verify(Data("not json".utf8)))
        XCTAssertThrowsError(try verify(envelope(), pid: "app_other"))
        XCTAssertThrowsError(try AppConfigVerifier.verify(envelope: envelope(), publicKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", expectedPid: nil))
    }

    func testTheDomainPrefixIsPartOfTheSignature() {
        XCTAssertEqual(AppConfigVerifier.domain, Data("sdkads-config-v1\n".utf8))
        XCTAssertEqual(AppConfigVerifier.domain.count, 17)
    }

    func testWrongTypeOrVersionIsRefused() throws {
        let key = TestSigner()
        var payload = basePayload()
        payload["typ"] = "bootstrap"
        XCTAssertThrowsError(try AppConfigVerifier.verify(envelope: key.envelope(payload), publicKey: key.publicKey, expectedPid: nil))
        payload = basePayload()
        payload["v"] = 2
        XCTAssertThrowsError(try AppConfigVerifier.verify(envelope: key.envelope(payload), publicKey: key.publicKey, expectedPid: nil))
        payload = basePayload()
        payload["kill"] = "yes"
        XCTAssertThrowsError(try AppConfigVerifier.verify(envelope: key.envelope(payload), publicKey: key.publicKey, expectedPid: nil))
        // A wrong prefix: the payload signed without the domain line.
        XCTAssertThrowsError(try AppConfigVerifier.verify(envelope: key.envelope(basePayload(), domain: Data()), publicKey: key.publicKey, expectedPid: nil))
        XCTAssertThrowsError(try AppConfigVerifier.verify(envelope: key.envelope(basePayload(), domain: Data("sdkads-config-v2\n".utf8)), publicKey: key.publicKey, expectedPid: nil))
        XCTAssertNoThrow(try AppConfigVerifier.verify(envelope: key.envelope(basePayload()), publicKey: key.publicKey, expectedPid: "app_1"))
    }

    func testTtlIsClampedAndUnreadablePlacementsAreLeftOut() throws {
        let key = TestSigner()
        var payload = basePayload()
        payload["ttl"] = 5
        payload["placements"] = [
            "ok_one": ["format": "MREC", "on": true, "refresh": 5_000, "everyN": 1],
            "Bad-Key": ["format": "Banner", "on": true],
            "no_format": ["on": true],
            "odd_format": ["format": "Video", "on": true],
            "on_as_int": ["format": "Banner", "on": 1],
        ]
        let config = try AppConfigVerifier.verify(envelope: key.envelope(payload), publicKey: key.publicKey, expectedPid: nil)
        XCTAssertEqual(config.ttl, 60)
        XCTAssertEqual(Array(config.placements.keys), ["ok_one"])
        XCTAssertNil(config.placements["ok_one"]?.refresh)
        XCTAssertNil(config.placements["ok_one"]?.everyN)
        XCTAssertEqual(AppConfig.clampTtl(nil), 900)
        XCTAssertEqual(AppConfig.clampTtl(100_000), 86_400)
        XCTAssertEqual(AppConfig.clampTtl(600), 600)
        payload["ttl"] = "900"
        XCTAssertEqual(try AppConfigVerifier.verify(envelope: key.envelope(payload), publicKey: key.publicKey, expectedPid: nil).ttl, 900)
    }

    func testStaleness() {
        let config = AppConfig(pid: "app_1", version: 1, ttl: 900)
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(config.isStale(fetchedAt: nil, now: now))
        XCTAssertFalse(config.isStale(fetchedAt: now.addingTimeInterval(-899), now: now))
        XCTAssertTrue(config.isStale(fetchedAt: now.addingTimeInterval(-900), now: now))
        XCTAssertTrue(config.isStale(fetchedAt: now.addingTimeInterval(60), now: now))
    }

    func testTheAdminsFormatWinsWithinWhatTheSlotAllows() {
        let embedded: Set<String> = ["Banner", "MREC", "Native"]
        func with(_ format: String) -> AppConfig {
            AppConfig(pid: "app_1", version: 1, placements: ["slot": PlacementConfig(format: format, on: true)])
        }
        XCTAssertEqual(ConfigRules.slotFormat(with("MREC"), placement: "slot", inCode: "Banner", allowed: embedded), "MREC")
        // A format the slot cannot show, another placement or no config: the code's.
        XCTAssertEqual(ConfigRules.slotFormat(with("Interstitial"), placement: "slot", inCode: "Banner", allowed: embedded), "Banner")
        XCTAssertEqual(ConfigRules.slotFormat(with("MREC"), placement: "other", inCode: "Native", allowed: embedded), "Native")
        XCTAssertEqual(ConfigRules.slotFormat(nil, placement: "slot", inCode: "Banner", allowed: embedded), "Banner")
    }

    func testFullScreenPlacementsThatAreOnArePreloaded() {
        let fullscreen: Set<String> = ["Interstitial", "Rewarded", "AppOpen"]
        let placements = [
            "banner": PlacementConfig(format: "Banner", on: true),
            "reward": PlacementConfig(format: "Rewarded", on: true),
            "after_match": PlacementConfig(format: "Interstitial", on: true),
            "off": PlacementConfig(format: "Interstitial", on: false),
        ]
        XCTAssertEqual(ConfigRules.preloadable(AppConfig(pid: "app_1", version: 1, placements: placements), fullscreen: fullscreen), ["after_match", "reward"])
        XCTAssertEqual(ConfigRules.preloadable(AppConfig(pid: "app_1", version: 1, kill: true, placements: placements), fullscreen: fullscreen), [])
        XCTAssertEqual(ConfigRules.preloadable(nil, fullscreen: fullscreen), [])
    }

    func testGate() {
        let placements = ["on_one": PlacementConfig(format: "Banner", on: true), "off_one": PlacementConfig(format: "Banner", on: false)]
        let config = AppConfig(pid: "app_1", version: 1, placements: placements)
        XCTAssertEqual(ConfigRules.gate(nil, placement: "on_one"), .ask)
        XCTAssertEqual(ConfigRules.gate(config, placement: "on_one"), .ask)
        XCTAssertEqual(ConfigRules.gate(config, placement: "off_one"), .placementOff)
        XCTAssertEqual(ConfigRules.gate(config, placement: "missing"), .ask)
        let killed = AppConfig(pid: "app_1", version: 1, kill: true, placements: placements)
        XCTAssertEqual(ConfigRules.gate(killed, placement: "on_one"), .killed)
        XCTAssertEqual(ConfigRules.gate(killed, placement: "missing"), .killed)
    }

    func testOfflineNetworkOnlyByTheConfig() {
        let placements = ["on_one": PlacementConfig(format: "Banner", on: true), "off_one": PlacementConfig(format: "Banner", on: false)]
        let config = AppConfig(pid: "app_1", version: 1, network: true, adFreePremium: true, placements: placements)
        XCTAssertFalse(ConfigRules.offlineNetworkAllowed(nil, placement: "on_one", premium: false))
        XCTAssertTrue(ConfigRules.offlineNetworkAllowed(config, placement: "on_one", premium: false))
        XCTAssertFalse(ConfigRules.offlineNetworkAllowed(config, placement: "on_one", premium: true))
        XCTAssertFalse(ConfigRules.offlineNetworkAllowed(config, placement: "off_one", premium: false))
        XCTAssertFalse(ConfigRules.offlineNetworkAllowed(config, placement: "missing", premium: false))
        let premiumAds = AppConfig(pid: "app_1", version: 1, network: true, adFreePremium: false, placements: placements)
        XCTAssertTrue(ConfigRules.offlineNetworkAllowed(premiumAds, placement: "on_one", premium: true))
        let noNetwork = AppConfig(pid: "app_1", version: 1, network: false, placements: placements)
        XCTAssertFalse(ConfigRules.offlineNetworkAllowed(noNetwork, placement: "on_one", premium: false))
        // Appodeal is switched off for the app, the chain's other networks are not.
        for (chain, allowed) in [(NetworkChain(steps: [ChainStep(source: "admob", unit: "u")]), true), (NetworkChain.none, false)] {
            let slot = PlacementConfig(format: "Banner", on: true, chain: chain)
            XCTAssertEqual(ConfigRules.offlineNetworkAllowed(AppConfig(pid: "app_1", version: 1, network: false, placements: ["on_one": slot]), placement: "on_one", premium: false), allowed)
        }
        let killed = AppConfig(pid: "app_1", version: 1, kill: true, network: true, placements: placements)
        XCTAssertFalse(ConfigRules.offlineNetworkAllowed(killed, placement: "on_one", premium: false))
    }

    func testOfflineFeedLayout() {
        XCTAssertEqual(PlacementConfig(format: "Banner", on: true, feedFirst: 3, feedStep: 5).offlineFeedLayout, FeedLayout(first: 3, step: 5, format: "Banner"))
        XCTAssertNil(PlacementConfig(format: "Banner", on: false, feedFirst: 3, feedStep: 5).offlineFeedLayout)
        XCTAssertNil(PlacementConfig(format: "Banner", on: true, feedFirst: 3).offlineFeedLayout)
        XCTAssertNil(PlacementConfig(format: "Interstitial", on: true, feedFirst: 3, feedStep: 5).offlineFeedLayout)
    }

    private func basePayload() -> [String: Any] {
        ["typ": "config", "v": 1, "pid": "app_1", "version": 7, "draft": true, "kill": false, "ttl": 900, "network": true, "adFreePremium": true, "placements": [:] as [String: Any]]
    }

    private func base64(_ url: String) -> String {
        var text = url.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return text
    }

    private func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

final class AudienceTests: XCTestCase {
    func testTheViewersPlaceIsTheServers() {
        // The numbers placement_access.audience_bucket gives on the server.
        XCTAssertEqual(AudienceRule.bucket(placementId: "plc_test", userId: "user-1"), 23)
        XCTAssertEqual(AudienceRule.bucket(placementId: "plc_test", userId: "user-2"), 41)
        XCTAssertEqual(AudienceRule.bucket(placementId: "plc_abc123", userId: "0f8fad5b-d9cb-469f-a165-70867728950e"), 63)
        XCTAssertEqual(AudienceRule.bucket(placementId: "plc_тест", userId: "u"), 13)
    }

    func testCountries() {
        let only = AudienceRule(placementId: "plc", geoMode: .only, geos: ["BR", "AR"])
        XCTAssertTrue(only.allows(geo: "BR", appVersion: nil, userId: nil))
        XCTAssertTrue(only.allows(geo: " br ", appVersion: nil, userId: nil))
        XCTAssertFalse(only.allows(geo: "US", appVersion: nil, userId: nil))
        // A country the SDK does not know is not one of the list.
        XCTAssertFalse(only.allows(geo: nil, appVersion: nil, userId: nil))
        let except = AudienceRule(placementId: "plc", geoMode: .except, geos: ["US"])
        XCTAssertFalse(except.allows(geo: "US", appVersion: nil, userId: nil))
        XCTAssertTrue(except.allows(geo: "BR", appVersion: nil, userId: nil))
        XCTAssertTrue(except.allows(geo: nil, appVersion: nil, userId: nil))
    }

    func testAppVersions() {
        XCTAssertEqual(AudienceRule.parseVersion("2.10.1 (345)"), [2, 10, 1, 0])
        XCTAssertEqual(AudienceRule.parseVersion("v2.1-beta"), [2, 1, 0, 0])
        XCTAssertNil(AudienceRule.parseVersion("beta"))
        let rule = AudienceRule(placementId: "plc", minVersion: "2.1", maxVersion: "3.0")
        XCTAssertTrue(rule.allows(geo: nil, appVersion: "2.1.0", userId: nil))
        XCTAssertTrue(rule.allows(geo: nil, appVersion: "2.10", userId: nil))
        XCTAssertTrue(rule.allows(geo: nil, appVersion: "3.0.0.0", userId: nil))
        XCTAssertFalse(rule.allows(geo: nil, appVersion: "2.0.9", userId: nil))
        XCTAssertFalse(rule.allows(geo: nil, appVersion: "3.0.1", userId: nil))
        // A version that cannot be read does not get a placement limited to some versions.
        XCTAssertFalse(rule.allows(geo: nil, appVersion: nil, userId: nil))
        XCTAssertFalse(rule.allows(geo: nil, appVersion: "beta", userId: nil))
    }

    func testTheShareOfTheAudience() {
        let rule = AudienceRule(placementId: "plc_test", percent: 30)
        XCTAssertTrue(rule.allows(geo: nil, appVersion: nil, userId: "user-1"))
        XCTAssertFalse(rule.allows(geo: nil, appVersion: nil, userId: "user-2"))
        // Without the viewer's ID the place is unknown.
        XCTAssertFalse(rule.allows(geo: nil, appVersion: nil, userId: nil))
        XCTAssertFalse(AudienceRule(placementId: "plc_test", percent: 0).allows(geo: nil, appVersion: nil, userId: "user-1"))
        XCTAssertTrue(AudienceRule(placementId: "plc_test", percent: 100).allows(geo: nil, appVersion: nil, userId: nil))
    }

    func testTheRuleComesWithTheConfig() throws {
        let key = TestSigner()
        func config(_ aud: Any) throws -> AppConfig {
            let payload: [String: Any] = [
                "typ": "config", "v": 1, "pid": "app_1", "version": 7, "kill": false, "ttl": 900, "network": true,
                "placements": ["slot_one": ["format": "Banner", "on": true, "aud": aud], "slot_two": ["format": "Banner", "on": true]],
            ]
            return try AppConfigVerifier.verify(envelope: key.envelope(payload), publicKey: key.publicKey, expectedPid: nil)
        }
        func allowed(_ config: AppConfig, _ placement: String, premium: Bool = false, geo: String?, version: String?, user: String?) -> Bool {
            ConfigRules.offlineNetworkAllowed(config, placement: placement, premium: premium, geo: geo, appVersion: version, userId: user)
        }
        let read = try config(["id": "plc_test", "mode": "only", "geos": ["BR"], "min": "2.1", "pct": 30] as [String: Any])
        XCTAssertEqual(read.placements["slot_one"]?.audience, AudienceRule(placementId: "plc_test", geoMode: .only, geos: ["BR"], minVersion: "2.1", percent: 30))
        XCTAssertNil(read.placements["slot_two"]?.audience)
        XCTAssertTrue(allowed(read, "slot_one", geo: "BR", version: "2.1", user: "user-1"))
        XCTAssertFalse(allowed(read, "slot_one", geo: "US", version: "2.1", user: "user-1"))
        XCTAssertFalse(allowed(read, "slot_one", geo: "BR", version: "2.0", user: "user-1"))
        XCTAssertFalse(allowed(read, "slot_one", geo: "BR", version: "2.1", user: "user-2"))
        // A placement without a rule is on for everybody.
        XCTAssertTrue(allowed(read, "slot_two", geo: nil, version: nil, user: nil))
        // A rule the SDK cannot read lets nobody in; the rest of the config still counts.
        let unreadable: [Any] = [
            ["mode": "only", "geos": ["BR"]] as [String: Any], ["id": "plc", "mode": "some"], ["id": "plc", "pct": "30"] as [String: Any], 7,
        ]
        for aud in unreadable {
            let odd = try config(aud)
            XCTAssertFalse(allowed(odd, "slot_one", geo: "BR", version: "2.1", user: "user-1"))
            XCTAssertTrue(allowed(odd, "slot_two", geo: "BR", version: "2.1", user: "user-1"))
        }
    }
}
