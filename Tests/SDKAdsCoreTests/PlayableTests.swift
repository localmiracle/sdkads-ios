import XCTest
@testable import SDKAdsCore

/// The cases every implementation of the rules answers the same (sdk/playable-cases.json).
final class PlayableTests: XCTestCase {
    private var shared: [String: Any] = [:]

    override func setUpWithError() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "playable-cases", withExtension: "json"))
        let data = try Data(contentsOf: url)
        shared = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func spec(_ example: String = "signed", deliveryId: String = "dlv_test", change: (inout [String: String]) -> Void = { _ in }) throws -> PlayableSpec? {
        var signed = try XCTUnwrap(shared[example] as? [String: String])
        let key = try XCTUnwrap(signed.removeValue(forKey: "key"))
        change(&signed)
        return PlayableSpecVerifier.verify(envelope: try JSONSerialization.data(withJSONObject: signed), publicKey: key, deliveryId: deliveryId)
    }

    func testTheSpecIsOursAndForThisShow() throws {
        let spec = try XCTUnwrap(spec())
        XCTAssertEqual(spec.revisionId, "plr_test")
        XCTAssertEqual(spec.reward, PlayableReward(policyId: "plc_test", type: "coins", amount: 50))
        XCTAssertEqual(spec.texts["goal"], "Complete level 1 to get 50 coins")
        XCTAssertNil(try self.spec(deliveryId: "dlv_other"))
        XCTAssertNil(try self.spec { $0["cfg"] = String(($0["cfg"] ?? "").dropLast(4)) + "AAAA" })
        XCTAssertNil(try self.spec { $0 = [:] })
        // A config of the app signed with the same key is no spec: another prefix is signed.
        XCTAssertNotEqual(PlayableSpecVerifier.domain, AppConfigVerifier.domain)
    }

    func testAGameWithoutAReward() throws {
        let spec = try XCTUnwrap(spec("signed_without_reward"))
        XCTAssertNil(spec.reward)
        XCTAssertEqual(spec.closeAfterMs, 5_000)
        XCTAssertEqual(spec.texts, ["label": "Ad", "close": "Close ad"])
    }

    func testTheSharedCases() throws {
        let rules = try XCTUnwrap(shared["rules"] as? [String: [[String: Any]]])
        let cases = try XCTUnwrap(shared["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 15)
        for item in cases {
            let name = try XCTUnwrap(item["name"] as? String)
            var spec = try XCTUnwrap(spec())
            spec.rules = try XCTUnwrap(PlayableSpecVerifier.rules(try XCTUnwrap(rules[try XCTUnwrap(item["rules"] as? String)])))
            spec.events.formUnion(try XCTUnwrap(shared["custom_events"] as? [String]))
            if !spec.rules.contains(where: \.givesReward) { spec.closeAfterMs = try XCTUnwrap(PlayableNumber.integer(shared["close_after_ms"])) }
            var log: [PlayableSignal] = []
            let engine = PlayableEngine(spec: spec) { log.append($0) }
            for step in try XCTUnwrap(item["steps"] as? [[String: Any]]) {
                let at = try XCTUnwrap(PlayableNumber.integer(step["at"]))
                let message = "\(name): \(step)"
                switch step["do"] as? String {
                case "show": engine.show(at)
                case "touch": engine.touch(at)
                case "background": engine.background(at)
                case "foreground": engine.foreground(at)
                case "wait": XCTAssertEqual(engine.secondsToClose(at), step["expect"] as? Int, message)
                case "tick":
                    let wanted = try XCTUnwrap(step["expect"] as? [[String: Any]])
                    let got = engine.tick(at)
                    XCTAssertEqual(got.map(\.event), wanted.compactMap { $0["event"] as? String }, message)
                    XCTAssertEqual(got.map(\.decision.actions), wanted.compactMap { $0["actions"] as? [String] }, message)
                case "signal":
                    let wanted = try XCTUnwrap(step["expect"] as? [String: Any])
                    let got = engine.signal(
                        at, trusted: step["trusted"] as? Bool ?? true, eventId: try XCTUnwrap(step["id"] as? String),
                        name: try XCTUnwrap(step["event"] as? String), payload: try XCTUnwrap(step["payload"] as? [String: Any])
                    )
                    XCTAssertEqual(got.accepted, wanted["accepted"] as? Bool, message)
                    XCTAssertEqual(got.actions, wanted["actions"] as? [String], message)
                    XCTAssertEqual(got.reason, wanted["reason"] as? String, message)
                default: XCTFail(message)
                }
            }
            XCTAssertEqual(Set(log.map(\.eventId)).count, log.count, "\(name): ids repeat")
            XCTAssertEqual(log.map(\.seq), Array(1..<(log.count + 1)))
        }
    }

    func testARuleThisSdkCannotFollowIsRefused() {
        func rules(_ change: [String: Any]) -> [PlayableRule]? {
            let goal: [String: Any] = ["on": "goal", "where": [:], "match": "any", "conditions": [["on": "custom:chest", "where": ["count_gte": 2]]], "actions": ["GRANT_REWARD"]]
            return PlayableSpecVerifier.rules([goal.merging(change) { $1 }])
        }
        XCTAssertNotNil(rules([:]))
        XCTAssertNil(rules(["match": "none"]))
        XCTAssertNil(rules(["conditions": [["on": "weather", "where": [:]]]]))
        XCTAssertNil(rules(["conditions": NSNull()]))
    }

    func testNothingPersonalIsTakenFromAGame() {
        let kept = PlayableEngine.clean("progress", ["level": 2, "percent": 400, "email": "a@example.com", "score": "5"])
        XCTAssertEqual(kept as? [String: Int64], ["level": 2])
        XCTAssertEqual(PlayableEngine.clean("custom:coins", ["value": 7, "name": "Ann"]) as? [String: Int64], ["value": 7])
        XCTAssertTrue(PlayableEngine.clean("progress", ["value": 7]).isEmpty)
        let link = PlayableEngine.clean("cta_click", ["url": "https://shop.example.com/a?user=1"])
        XCTAssertEqual(link as? [String: String], ["host": "shop.example.com"])
        XCTAssertTrue(PlayableEngine.clean("progress", ["level": true]).isEmpty)
    }
}
