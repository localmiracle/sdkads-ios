import CryptoKit
import XCTest
@testable import SDKAdsCore

/// ТЗ 5, 5.2: the chain of ad networks, by country, with floors and timeouts.
final class NetworkChainTests: XCTestCase {
    private let appodeal = ChainStep(source: "appodeal", timeoutMs: 4_000)
    private let admob = ChainStep(source: "admob", unit: "ca-app-pub-1/2", floorEcpm: 1.5, timeoutMs: 3_000)
    private let unity = ChainStep(source: "unity", unit: "Banner_iOS", timeoutMs: 2_000)

    /// Time and sources of a chain under test.
    private final class Bench {
        private final class Timer {
            let at: Int
            let block: () -> Void
            var over = false

            init(at: Int, block: @escaping () -> Void) {
                self.at = at
                self.block = block
            }
        }

        var now = 0
        var wanted = true
        var log: [String] = []
        var answers: [String: (SourceAnswer) -> Void] = [:]
        var atOnce: [String: SourceAnswer] = [:]
        private var timers: [Timer] = []

        func run(_ steps: [ChainStep], paused: Set<String> = []) -> ChainRunner {
            let runner = ChainRunner(
                steps: steps,
                load: { step, answer in
                    self.log.append("load \(step.source)")
                    self.answers[step.source] = answer
                    if let known = self.atOnce[step.source] { answer(known) }
                    return { self.log.append("stop \(step.source)") }
                },
                schedule: { delay, block in
                    let timer = Timer(at: self.now + delay, block: block)
                    self.timers.append(timer)
                    return { timer.over = true }
                },
                nowMs: { self.now },
                onAttempt: { step, result, latency in self.log.append("\(step.source) \(result.rawValue) \(latency)") },
                onDone: { self.log.append("done \($0?.source ?? "none")") },
                skip: { paused.contains($0.source) },
                isWanted: { self.wanted }
            )
            runner.start()
            return runner
        }

        func pass(_ ms: Int) {
            now += ms
            for timer in timers where timer.at <= now && !timer.over {
                timer.over = true
                timer.block()
            }
        }

        var ends: Int { log.filter { $0.hasPrefix("done") }.count }
    }

    func testTheFirstSourceWithAnAdWins() {
        let bench = Bench()
        _ = bench.run([admob, appodeal, unity])
        bench.pass(500)
        bench.answers["admob"]?(.noFill)
        bench.pass(700)
        bench.answers["appodeal"]?(.ready(ecpm: nil))
        XCTAssertEqual(bench.log, ["load admob", "stop admob", "admob no_fill 500", "load appodeal", "done appodeal"])
        // Nothing after the end: neither a late answer nor a timer.
        bench.answers["admob"]?(.ready(ecpm: 9))
        bench.answers["appodeal"]?(.failed)
        bench.pass(60_000)
        XCTAssertEqual(bench.log.last, "done appodeal")
        XCTAssertEqual(bench.ends, 1)
    }

    func testAnErrorATimeoutAndAPriceBelowTheFloorMoveOn() {
        let bench = Bench()
        _ = bench.run([unity, admob, appodeal])
        bench.pass(1_999)
        XCTAssertEqual(bench.log, ["load unity"])
        bench.pass(1)
        // The late ad of a step that is over changes nothing.
        bench.answers["unity"]?(.ready(ecpm: 5))
        bench.answers["admob"]?(.ready(ecpm: 1.49))
        bench.answers["appodeal"]?(.failed)
        XCTAssertEqual(bench.log, [
            "load unity", "stop unity", "unity timeout 2000", "load admob", "stop admob", "admob no_fill 0",
            "load appodeal", "stop appodeal", "appodeal error 0", "done none",
        ])
    }

    func testASourceMayAnswerInsideLoad() {
        let bench = Bench()
        bench.atOnce = ["admob": .failed, "unity": .failed, "appodeal": .ready(ecpm: 0.1)]
        _ = bench.run([admob, unity, appodeal])
        XCTAssertEqual(bench.log.filter { !$0.hasPrefix("load") && !$0.hasPrefix("stop") }, ["admob error 0", "unity error 0", "done appodeal"])
        bench.pass(60_000)
        XCTAssertEqual(bench.ends, 1)
    }

    func testAnEmptyChainEndsAtOnce() {
        let bench = Bench()
        let runner = bench.run([])
        runner.start()
        XCTAssertEqual(bench.log, ["done none"])
    }

    func testASlotNobodyWaitsForEndsTheChain() {
        let bench = Bench()
        _ = bench.run([admob, appodeal])
        bench.wanted = false
        bench.answers["admob"]?(.ready(ecpm: 5))
        XCTAssertEqual(bench.log, ["load admob", "stop admob", "done none"])
    }

    func testTheWholeChainHasALimit() {
        let bench = Bench()
        _ = bench.run((0..<4).map { ChainStep(source: "net\($0)", timeoutMs: 12_000) })
        for ms in [12_000, 12_000, 6_000] { bench.pass(ms) }
        XCTAssertEqual(Array(bench.log.suffix(2)), ["net2 timeout 6000", "done none"])
        XCTAssertFalse(bench.log.contains("load net3"))
    }

    /// A finished chain must not keep the app's callback, and the screen in it, alive.
    func testAFinishedChainIsReleased() {
        final class Screen {}
        for answer in [SourceAnswer.ready(ecpm: nil), .noFill, .failed] {
            weak var screen: Screen?
            do {
                let held = Screen()
                screen = held
                var pending: ((SourceAnswer) -> Void)?
                ChainRunner(
                    steps: [ChainStep(source: "appodeal", timeoutMs: 100)],
                    load: { _, answer in
                        pending = answer
                        return {}
                    },
                    schedule: { delay, block in
                        let item = DispatchWorkItem(block: block)
                        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: item)
                        return { item.cancel() }
                    },
                    nowMs: { 0 },
                    onAttempt: { _, _, _ in },
                    onDone: { _ in _ = held }
                ).start()
                pending?(answer)
                pending = nil
            }
            // The main queue still has the cancelled timer; it must not hold the screen.
            XCTAssertNil(screen)
        }
    }

    func testAPausedNetworkIsNotAsked() {
        let bench = Bench()
        _ = bench.run([admob, unity, appodeal], paused: ["admob", "appodeal"])
        bench.answers["unity"]?(.noFill)
        XCTAssertEqual(bench.log, ["load unity", "stop unity", "unity no_fill 0", "done none"])
    }

    func testTheConfigSaysWhenANetworkIsPaused() throws {
        func breaker(_ value: String) throws -> BreakerRule? { try config(#""breaker":\#(value)"#).breaker }
        XCTAssertEqual(try breaker(#"{"errors":3,"pause":600}"#), BreakerRule(errors: 3, pauseMs: 600_000))
        XCTAssertEqual(try breaker(#"{"errors":3,"pause":99999999}"#), BreakerRule(errors: 3, pauseMs: 86_400_000))
        for off in ["null", "[3]", #"{"errors":1,"pause":600}"#, #"{"errors":3,"pause":0}"#, #"{"errors":3}"#] { XCTAssertNil(try breaker(off), off) }
    }

    func testAnUnknownPricePassesTheFloor() {
        XCTAssertFalse(admob.isBelowFloor(nil))
        XCTAssertFalse(admob.isBelowFloor(1.5))
        XCTAssertTrue(admob.isBelowFloor(1.4))
        XCTAssertFalse(appodeal.isBelowFloor(0))
    }

    /// The placement of a signed config with `chain`; nil when the SDK leaves the placement out.
    private func placement(_ chain: String) throws -> PlacementConfig? {
        try config(#""placements":{"main_banner":{"format":"Banner","on":true,"chain":\#(chain)}}"#).placements["main_banner"]
    }

    private func config(_ fields: String) throws -> AppConfig {
        func url(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let key = Curve25519.Signing.PrivateKey()
        let raw = Data(#"{"typ":"config","v":1,"pid":"app","version":1,"network":true,\#(fields)}"#.utf8)
        let envelope = try JSONSerialization.data(withJSONObject: [
            "cfg": url(raw), "sig": url(try key.signature(for: AppConfigVerifier.domain + raw)), "alg": "Ed25519",
        ])
        return try AppConfigVerifier.verify(envelope: envelope, publicKey: url(key.publicKey.rawRepresentation), expectedPid: "app")
    }

    func testTheConfigNamesTheChainOfEachCountry() throws {
        let chain = try XCTUnwrap(placement(#"""
        {"steps":[{"src":"appodeal","ms":4000},{"src":"admob","unit":"ca-app-pub-1/2","floor":1.5,"ms":3000}],
         "geo":[{"geos":["BR","AR"],"steps":[{"src":"unity","unit":"Banner_iOS","ms":2000}]},{"geos":["DE"],"steps":[]}]}
        """#)?.chain)
        XCTAssertEqual(chain.steps(for: "US"), [appodeal, admob])
        XCTAssertEqual(chain.steps(for: nil), [appodeal, admob])
        XCTAssertEqual(chain.steps(for: "AR"), [unity])
        XCTAssertEqual(chain.steps(for: "DE"), [])
        XCTAssertNil(try XCTUnwrap(placement("null")).chain)
    }

    func testOddNumbersAreBoundAndAMalformedChainAsksNoNetwork() throws {
        let steps = try XCTUnwrap(placement(#"{"steps":[{"src":"appodeal","floor":2,"ms":1},{"src":"newnetwork","ms":99999},{"src":"unity"}]}"#)?.chain?.steps)
        XCTAssertEqual(steps.map(\.timeoutMs), [1_000, 15_000, 4_000])
        XCTAssertEqual(steps[0].floorEcpm, 2)
        for bad in ["[]", #"{"steps":{}}"#, #"{"steps":[{"ms":1}]}"#, #"{"geo":[{"geos":"BR"}]}"#, #"{"geo":[1]}"#] {
            // Not "no chain", which means Appodeal alone; the placement stays known.
            XCTAssertEqual(try placement(bad)?.chain, NetworkChain.none, bad)
        }
    }

    func testTheOfferIsAppodealsOnlyWhereTheChainAsksIt() {
        let ready = NetworkOffer.ready(loaded: true, predictedEcpm: 2)
        let high = ChainStep(source: "appodeal", floorEcpm: 3)
        XCTAssertEqual(NetworkOffer.ofChain(nil, appodeal: ready), ready)
        XCTAssertEqual(NetworkOffer.ofChain([admob, appodeal], appodeal: ready), ready)
        XCTAssertFalse(NetworkOffer.ofChain([admob], appodeal: ready).available)
        XCTAssertFalse(NetworkOffer.ofChain([], appodeal: ready).available)
        // Its ad is below every floor of its steps: no ad for this slot, though it may load another.
        XCTAssertEqual(NetworkOffer.ofChain([high], appodeal: ready), NetworkOffer(available: true, loaded: false))
        XCTAssertEqual(NetworkOffer.ofChain([high, ChainStep(source: "appodeal", floorEcpm: 1)], appodeal: ready), ready)
        XCTAssertFalse(NetworkOffer.ofChain([appodeal], appodeal: .unavailable()).available)
    }

    func testANetworkWithAnAdapterCanTakeTheSlotWithoutAppodeal() {
        let hasAdmob = { (source: String) in source == "admob" }
        let anyone = NetworkOffer(available: true)
        let nothingReady = NetworkOffer.ready(loaded: false, predictedEcpm: nil)
        let ready = NetworkOffer.ready(loaded: true, predictedEcpm: 2)
        XCTAssertEqual(NetworkOffer.ofChain([admob], appodeal: .unavailable(), canAsk: hasAdmob), anyone)
        // Appodeal has nothing ready: that says nothing about AdMob, whose price is not known either.
        XCTAssertEqual(NetworkOffer.ofChain([appodeal, admob], appodeal: nothingReady, canAsk: hasAdmob), anyone)
        XCTAssertEqual(NetworkOffer.ofChain([ChainStep(source: "appodeal", floorEcpm: 3), admob], appodeal: ready, canAsk: hasAdmob), anyone)
        XCTAssertEqual(NetworkOffer.ofChain([admob, appodeal], appodeal: ready, canAsk: hasAdmob), ready)
        // Unity has no adapter; without a chain only Appodeal counts.
        XCTAssertFalse(NetworkOffer.ofChain([unity], appodeal: .unavailable(), canAsk: hasAdmob).available)
        XCTAssertFalse(NetworkOffer.ofChain(nil, appodeal: .unavailable(), canAsk: hasAdmob).available)
    }

    func testAKeptAdThatWinsAtOnceIsNotStopped() {
        let bench = Bench()
        bench.atOnce = ["admob": .ready(ecpm: nil)]
        _ = bench.run([admob, appodeal])
        XCTAssertEqual(bench.log, ["load admob", "done admob"])
    }

    func testTheCountryOfTheAnswer() {
        XCTAssertEqual(ViewerGeo.parse(" br "), "BR")
        for bad in [nil, "", "BRA", "B1", "<x"] { XCTAssertNil(ViewerGeo.parse(bad)) }
    }

    func testThePanelShowsTheChainOfTheCountry() {
        XCTAssertEqual(DebugChain.text(steps: [admob, appodeal], appodealPresent: true, premium: false), "SDK Ads → AdMob (нет в приложении, от $1.5, 3 с) → Appodeal (4 с)")
        XCTAssertEqual(DebugChain.text(steps: [admob], appodealPresent: false, premium: false, adapters: ["admob"]), "SDK Ads → AdMob (от $1.5, 3 с)")
        XCTAssertEqual(DebugChain.text(steps: [appodeal], appodealPresent: false, premium: false), "SDK Ads → Appodeal (нет в приложении, 4 с)")
        XCTAssertEqual(DebugChain.text(steps: [], appodealPresent: true, premium: false), "только SDK Ads (сетей в цепочке нет)")
        XCTAssertEqual(DebugChain.text(steps: [appodeal], appodealPresent: true, premium: true), "без рекламы (подписчик)")

        let chain = NetworkChain(steps: [appodeal], geo: [.init(geos: ["BR"], steps: [])])
        let config = DebugConfig(sdkVersion: "0.9.0", platform: "iOS", initialized: true, appodealPresent: true,
                                 appConfig: AppConfig(pid: "app", version: 1, placements: ["p": PlacementConfig(format: "Banner", on: true, chain: chain)]), geo: "BR")
        let text = DebugReport.build(config: config, placements: [DebugPlacement(key: "p", format: "Banner", chain: .withNetwork, lastRequest: nil)], events: []).text()
        XCTAssertTrue(text.contains("Страна: BR"))
        XCTAssertTrue(text.contains("Цепочка: только SDK Ads (сетей в цепочке нет)"))
    }

    func testTheRequestAfterTheChainKeepsItsAttempts() {
        func request(_ id: String, _ decision: String, _ result: String) -> DebugRequest {
            DebugRequest(at: Date(), requestId: id, decision: decision, fromServer: true, noFillReason: nil, attempts: [DebugAttempt(source: "sdkads", result: result, latencyMs: 1)])
        }
        let traces = PlacementTraces()
        traces.request("p", format: "Banner", chain: .withNetwork, request: request("r1", "network", "no_fill"))
        traces.attempt("p", requestId: "r1", attempt: DebugAttempt(source: "admob", result: "error", latencyMs: 0))
        traces.request("p", format: "Banner", chain: .afterNetwork, request: request("r2", "house", "fill"), continues: true)
        XCTAssertEqual(traces.snapshot()[0].lastRequest?.attempts.map { "\($0.source) \($0.result)" }, ["sdkads no_fill", "admob error", "sdkads fill"])
        traces.request("p", format: "Banner", chain: .withNetwork, request: request("r3", "network", "no_fill"))
        XCTAssertEqual(traces.snapshot()[0].lastRequest?.attempts.count, 1)
    }

    func testEventsNameEverySource() {
        let common = EventCommon(appVersion: nil, sdkVersion: "0.9.0", osVersion: nil, networkType: nil, userId: nil, consent: nil)
        for source in ["sdkads", "appodeal", "admob", "unity", "applovin"] {
            var event = SdkEvent(kind: .sourceAttempt, at: Date())
            event.source = EventSource(rawValue: source)
            event.result = .timeout
            XCTAssertEqual(event.json(common: common)?["source"] as? String, source)
        }
    }
}
