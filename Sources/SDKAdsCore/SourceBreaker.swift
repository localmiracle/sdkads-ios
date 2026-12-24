import Foundation

/// When a failing network is passed over (ТЗ 5.2): after `errors` failures in a row, for `pauseMs`. From the app's config.
public struct BreakerRule: Equatable {
    public let errors: Int
    public let pauseMs: Int

    public init(errors: Int, pauseMs: Int) {
        self.errors = errors
        self.pauseMs = pauseMs
    }
}

/// Remembers which networks keep failing, so a chain does not wait for them (ТЗ 5.2). An error or a
/// timeout is a failure; an ad, or an answer that there is none, starts the count again. After a
/// pause the network is tried once more: one more failure pauses it again at once.
///
/// Counted per network and ad format: a network not started for rewarded ads still shows banners.
/// Kept in memory only, a new launch tries every network again. Not thread-safe.
public final class SourceBreaker {
    private struct Key: Hashable {
        let source: String
        let format: String
    }

    private struct State {
        var failures = 0
        var pausedAt: Int?
    }

    private let nowMs: () -> Int
    private var states: [Key: State] = [:]

    public init(nowMs: @escaping () -> Int) {
        self.nowMs = nowMs
    }

    /// Whether the chain passes `source` over for `format`; never without a `rule`.
    public func isPaused(source: String, format: String, rule: BreakerRule?) -> Bool {
        guard let rule, let pausedAt = states[Key(source: source, format: format)]?.pausedAt else { return false }
        return nowMs() - pausedAt < rule.pauseMs
    }

    /// The answer of `source`.
    public func record(source: String, format: String, result: SourceResult, rule: BreakerRule?) {
        let key = Key(source: source, format: format)
        guard let rule, result == .error || result == .timeout else {
            states[key] = nil
            return
        }
        var state = states[key] ?? State()
        state.failures += 1
        if state.failures >= rule.errors { state.pausedAt = nowMs() }
        states[key] = state
    }
}
