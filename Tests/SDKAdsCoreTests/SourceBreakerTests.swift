import XCTest
@testable import SDKAdsCore

/// ТЗ 5.2: a network that keeps failing is passed over for a while.
final class SourceBreakerTests: XCTestCase {
    private let rule = BreakerRule(errors: 3, pauseMs: 600_000)
    private var now = 0
    private lazy var breaker = SourceBreaker { [unowned self] in self.now }

    private func record(_ results: SourceResult...) {
        for result in results { breaker.record(source: "appodeal", format: "Banner", result: result, rule: rule) }
    }

    private func paused(source: String = "appodeal", format: String = "Banner") -> Bool {
        breaker.isPaused(source: source, format: format, rule: rule)
    }

    func testSeveralFailuresInARowPauseTheNetwork() {
        record(.error, .timeout)
        XCTAssertFalse(paused())
        record(.error)
        XCTAssertTrue(paused())
        // Only this network and format.
        XCTAssertFalse(paused(format: "Rewarded"))
        XCTAssertFalse(paused(source: "admob"))
        now = 599_999
        XCTAssertTrue(paused())
        now = 600_000
        XCTAssertFalse(paused())
        // A pause made shorter in the admin counts at once.
        now = 100_000
        XCTAssertTrue(paused())
        XCTAssertFalse(breaker.isPaused(source: "appodeal", format: "Banner", rule: BreakerRule(errors: 3, pauseMs: 60_000)))
    }

    func testAnAnswerStartsTheCountAgain() {
        record(.error, .error, .noFill, .error, .error)
        XCTAssertFalse(paused())
        record(.fill, .error, .error)
        XCTAssertFalse(paused())
    }

    func testAfterThePauseOneFailureIsEnough() {
        record(.error, .error, .error)
        now = 700_000
        record(.timeout)
        XCTAssertTrue(paused())
        now = 1_300_000
        XCTAssertFalse(paused())
        record(.noFill, .timeout)
        XCTAssertFalse(paused())
    }

    func testWithoutARuleNothingIsPaused() {
        record(.error, .error, .error)
        XCTAssertFalse(breaker.isPaused(source: "appodeal", format: "Banner", rule: nil))
        breaker.record(source: "appodeal", format: "Banner", result: .error, rule: nil)
        XCTAssertFalse(paused())
    }
}
