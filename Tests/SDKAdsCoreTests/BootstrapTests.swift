import Foundation
import XCTest
@testable import SDKAdsCore

// The same vector as the Android SDK tests: signed by the server's Python code (cryptography, Ed25519).
private let vectorPublicKey = "0EqyMnQrtKs6E2i9RhXk5tAiSrcaAWuvhSCjMsl3hzc"
private let vectorSignature = "qISKNiw8YycF6JAfeGEP8Rqz6FDe88XTPeNPZYqfJvyK4Vur0gOJigB_WYYWskDuZXf0-r34rDMbgXdUrm04Cw"
private let vectorCanonical =
    #"{"bat":"bat_testtokenvalue","bid":"com.company.app","ep":"https://jade-pulse-ab12.sdkads.online","exp":2000000000,"iat":1700000000,"own":"own_test","pid":"app_test1","v":1}"#
private let vectorJson =
    #"{"alg":"Ed25519","bat":"bat_testtokenvalue","bid":"com.company.app","ep":"https://jade-pulse-ab12.sdkads.online","exp":2000000000,"iat":1700000000,"own":"own_test","pid":"app_test1","sig":""# + vectorSignature + #"","v":1}"#

final class CanonicalJsonTests: XCTestCase {
    func testSortsKeysAndOmitsSpaces() {
        let encoded = CanonicalJson.stringify([
            "v": .integer(1),
            "bid": .string("com.company.app"),
            "ep": .string("https://jade-pulse-ab12.sdkads.online"),
        ])
        XCTAssertEqual(#"{"bid":"com.company.app","ep":"https://jade-pulse-ab12.sdkads.online","v":1}"#, encoded)
    }

    func testMatchesPythonDumpForBootstrapBody() throws {
        let fields = try CanonicalJson.parseObject(vectorJson).filter { !["sig", "alg", "pk"].contains($0.key) }
        XCTAssertEqual(vectorCanonical, CanonicalJson.stringify(fields))
    }

    func testEscapesLikePython() {
        XCTAssertEqual(#""a\"b\\c\n""#, CanonicalJson.quote("a\"b\\c\n"))
        XCTAssertEqual(#""\u0001\u001f""#, CanonicalJson.quote("\u{01}\u{1F}"))
        // ensure_ascii=False: non-ASCII text is written as it is.
        XCTAssertEqual("\"приложение 😀\"", CanonicalJson.quote("приложение 😀"))
    }

    func testReadsEscapesAndSurrogatePairs() throws {
        let fields = try CanonicalJson.parseObject(#"{"a":"\u043f\ud83d\ude00\/\t"}"#)
        XCTAssertEqual(.string("п😀/\t"), fields["a"])
    }

    func testRejectsWhatTheServerNeverSigns() {
        for raw in [
            #"{"a":{"b":1}}"#,
            #"{"a":[1]}"#,
            #"{"a":1.5}"#,
            #"{"a":1e3}"#,
            #"{"a":null}"#,
            #"{"a":1,"a":2}"#,
            #"{"a":"\ud83d"}"#,
            #"{"a":99999999999999999999}"#,
            #"{"a":1} x"#,
            "{\"a\":\"line\nbreak\"}",
        ] {
            XCTAssertThrowsError(try CanonicalJson.parseObject(raw), raw)
        }
    }
}

final class Ed25519Tests: XCTestCase {
    func testVerifiesPythonCryptographyVector() throws {
        let fields = try CanonicalJson.parseObject(vectorJson).filter { !["sig", "alg", "pk"].contains($0.key) }
        XCTAssertTrue(Ed25519.verify(
            publicKey: try XCTUnwrap(Base64Url.decode(vectorPublicKey)),
            message: CanonicalJson.payloadBytes(fields),
            signature: try XCTUnwrap(Base64Url.decode(vectorSignature))
        ))
    }

    func testRejectsTamperedPayload() throws {
        var fields = try CanonicalJson.parseObject(vectorJson).filter { !["sig", "alg", "pk"].contains($0.key) }
        fields["bat"] = .string("bat_tampered")
        XCTAssertFalse(Ed25519.verify(
            publicKey: try XCTUnwrap(Base64Url.decode(vectorPublicKey)),
            message: CanonicalJson.payloadBytes(fields),
            signature: try XCTUnwrap(Base64Url.decode(vectorSignature))
        ))
    }

    func testRejectsKeysAndSignaturesOfTheWrongSize() {
        XCTAssertFalse(Ed25519.verify(publicKey: Data(count: 31), message: Data(), signature: Data(count: 64)))
        XCTAssertFalse(Ed25519.verify(publicKey: Data(count: 32), message: Data(), signature: Data(count: 63)))
    }
}

final class BootstrapVerifierTests: XCTestCase {
    private func verify(
        _ json: String = vectorJson,
        now: Int64 = 1_700_000_100,
        bundleId: String? = "com.company.app",
        apex: String = "sdkads.online"
    ) throws -> BootstrapDocument {
        try BootstrapVerifier.verify(json: json, pinnedPublicKey: vectorPublicKey, now: now, expectedBundleId: bundleId, edgeApex: apex)
    }

    func testAcceptsValidDocument() throws {
        let document = try verify()
        XCTAssertEqual("https://jade-pulse-ab12.sdkads.online", document.endpoint)
        XCTAssertEqual("bat_testtokenvalue", document.accessToken)
        XCTAssertEqual("com.company.app", document.bundleId)
        XCTAssertEqual(2_000_000_000, document.expiresAt)
    }

    func testRejectsExpiredDocument() {
        XCTAssertThrowsError(try verify(now: 2_000_000_001))
    }

    func testRejectsBundleMismatch() {
        XCTAssertThrowsError(try verify(bundleId: "com.other.app"))
    }

    func testRejectsForeignEndpointHost() {
        XCTAssertThrowsError(try verify(apex: "example.com"))
    }

    func testRejectsTamperedDocument() {
        XCTAssertThrowsError(try verify(vectorJson.replacingOccurrences(of: "bat_testtokenvalue", with: "bat_othertoken")))
    }

    func testRejectsAnotherAlgorithm() {
        XCTAssertThrowsError(try verify(vectorJson.replacingOccurrences(of: #""alg":"Ed25519""#, with: #""alg":"none""#)))
    }

    func testRejectsSuffixSpoofedEndpoint() {
        XCTAssertFalse(isEdgeHost("sdkads.online.evil.com", apex: "sdkads.online"))
        XCTAssertFalse(isEdgeHost("notsdkads.online", apex: "sdkads.online"))
        XCTAssertTrue(isEdgeHost("jade-pulse-ab12.sdkads.online", apex: "sdkads.online"))
        XCTAssertTrue(isEdgeHost("sdkads.online", apex: "sdkads.online"))
        XCTAssertFalse(isEdgeHost("", apex: "sdkads.online"))
    }

    func testAcceptsPrettyPrintedDocument() throws {
        let pretty = """
        {
          "alg": "Ed25519",
          "bat": "bat_testtokenvalue",
          "bid": "com.company.app",
          "ep": "https://jade-pulse-ab12.sdkads.online",
          "exp": 2000000000,
          "iat": 1700000000,
          "own": "own_test",
          "pid": "app_test1",
          "sig": "\(vectorSignature)",
          "v": 1
        }
        """
        XCTAssertEqual("bat_testtokenvalue", try verify(pretty).accessToken)
    }

    func testRejectsOversizedDocument() {
        XCTAssertThrowsError(try verify(String(repeating: " ", count: BootstrapVerifier.maxDocumentBytes) + vectorJson))
    }
}

final class IdsTests: XCTestCase {
    func testAcceptsHexConfigId() throws {
        XCTAssertEqual("d7f142b0d894cfc7aea8", try Ids.requireConfigId(" d7f142b0d894cfc7aea8 "))
    }

    func testRejectsPathTraversal() {
        for raw in ["../evil", "a/b", "", "short", "d7f142b0d894cfc7aea8\n/x", "d7f142b0%2e%2e"] {
            XCTAssertThrowsError(try Ids.requireConfigId(raw), raw)
        }
    }
}
