import XCTest
@testable import SDKAdsCore

final class RequestSigningTests: XCTestCase {
    private let query = [("placement", "match banner"), ("geo", "BR"), ("app_version", "2.0 (beta)+1")]

    func testSharedTestVector() {
        XCTAssertEqual(RequestSigning.canonicalQuery(query), "app_version=2.0%20%28beta%29%2B1&geo=BR&placement=match%20banner")
        let base = RequestSigning.base(
            method: "get", path: "/api/v1/ad", query: query, time: 1_766_400_000,
            nonce: "00112233445566778899aabbccddeeff", emulator: false, vpn: true, body: Data()
        )
        XCTAssertEqual(base, """
        v1
        GET
        /api/v1/ad
        app_version=2.0%20%28beta%29%2B1&geo=BR&placement=match%20banner
        1766400000
        00112233445566778899aabbccddeeff
        0
        1
        e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
        """)
        XCTAssertEqual(RequestSigning.signature(key: "bat_test_key", base: base), "dd07423838f72218021561ef576ba65f278146c727bef73c3c13824085f37dfd")
    }

    func testHeadersCarryNoKey() {
        let headers = RequestSigning.headers(
            appId: "app_1", key: "bat_test_key", method: "GET", path: "/api/v1/ad", query: query, body: Data(),
            time: 1_766_400_000, nonce: "00112233445566778899aabbccddeeff", emulator: false, vpn: true
        )
        XCTAssertEqual(headers["X-SDK-App"], "app_1")
        XCTAssertEqual(headers["X-SDK-Time"], "1766400000")
        XCTAssertEqual(headers["X-SDK-Emulator"], "0")
        XCTAssertEqual(headers["X-SDK-Vpn"], "1")
        XCTAssertEqual(headers["X-SDK-Signature"], "dd07423838f72218021561ef576ba65f278146c727bef73c3c13824085f37dfd")
        XCTAssertFalse(headers.values.contains("bat_test_key"))
    }

    func testEncodingSortingAndBody() {
        XCTAssertEqual(RequestSigning.encode("a~b-c._d é/+&="), "a~b-c._d%20%C3%A9%2F%2B%26%3D")
        XCTAssertEqual(RequestSigning.canonicalQuery([("b", "2"), ("a", "z"), ("a", "y")]), "a=y&a=z&b=2")
        XCTAssertEqual(RequestSigning.canonicalQuery([]), "")
        let post = RequestSigning.base(method: "POST", path: "/api/v1/sdk-events", query: [], time: 1, nonce: "n", emulator: true, vpn: false, body: Data("abc".utf8))
        XCTAssertTrue(post.hasSuffix("\n\n1\nn\n1\n0\nba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertEqual(RequestSigning.nonce(UUID(uuidString: "0F8FAD5B-D9CB-469F-A165-70867728950E") ?? UUID()), "0f8fad5bd9cb469fa16570867728950e")
    }

    func testVpnInterfaces() {
        XCTAssertTrue(VpnInterfaces.active(scopedInterfaces: ["en0", "utun3"]))
        XCTAssertTrue(VpnInterfaces.active(scopedInterfaces: ["ppp0"]))
        XCTAssertTrue(VpnInterfaces.active(scopedInterfaces: ["ipsec0"]))
        XCTAssertTrue(VpnInterfaces.active(scopedInterfaces: ["TAP0"]))
        XCTAssertFalse(VpnInterfaces.active(scopedInterfaces: ["en0", "pdp_ip0"]))
        XCTAssertFalse(VpnInterfaces.active(scopedInterfaces: []))
    }
}

final class SigningClockTests: XCTestCase {
    func testTheServerTimeCorrectsLaterSignatures() {
        let clock = SigningClock()
        let now = Date(timeIntervalSince1970: 1_766_400_000.7)
        XCTAssertEqual(clock.signingTime(now: now), 1_766_400_000)
        XCTAssertTrue(clock.adjust(serverTime: "1766400900", now: now))
        XCTAssertEqual(clock.signingTime(now: now), 1_766_400_900)
        XCTAssertEqual(clock.signingTime(now: now.addingTimeInterval(10)), 1_766_400_910)
        XCTAssertTrue(clock.adjust(serverTime: " 1766399000 ", now: now))
        XCTAssertEqual(clock.signingTime(now: now), 1_766_399_000)
    }

    func testAnInvalidServerTimeChangesNothing() {
        let clock = SigningClock()
        let now = Date(timeIntervalSince1970: 1_766_400_000)
        for header in [nil, "", "abc", "-5", "0", "1.5", "17664000001234"] {
            XCTAssertFalse(clock.adjust(serverTime: header, now: now), header ?? "nil")
        }
        XCTAssertEqual(clock.signingTime(now: now), 1_766_400_000)
    }
}
