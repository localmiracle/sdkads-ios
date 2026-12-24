import Foundation

/// One ad network of a placement's chain (ТЗ 5.2): its `source` (`EventSource`, or a network this
/// SDK does not know yet), its ad `unit` (none for Appodeal, which is asked as a whole), the lowest
/// eCPM in USD worth showing and how long it may take to have an ad.
public struct ChainStep: Equatable {
    public static let defaultTimeoutMs = 4_000
    /// Same bounds as the server.
    public static let timeoutRange = 1_000...15_000

    public let source: String
    public let unit: String?
    public let floorEcpm: Double?
    public let timeoutMs: Int

    public init(source: String, unit: String? = nil, floorEcpm: Double? = nil, timeoutMs: Int = defaultTimeoutMs) {
        self.source = source
        self.unit = unit
        self.floorEcpm = floorEcpm
        self.timeoutMs = min(max(timeoutMs, Self.timeoutRange.lowerBound), Self.timeoutRange.upperBound)
    }

    /// An ad whose price the source does not tell (or tells as 0) is taken: the floor is only for known prices.
    public func isBelowFloor(_ ecpm: Double?) -> Bool {
        guard let floorEcpm, let ecpm else { return false }
        return ecpm > 0 && ecpm < floorEcpm
    }
}

/// A placement's chain from the config: `steps` for every country but those of a group in `geo`.
public struct NetworkChain: Equatable {
    public struct GeoSteps: Equatable {
        public let geos: Set<String>
        public let steps: [ChainStep]

        public init(geos: Set<String>, steps: [ChainStep]) {
            self.geos = geos
            self.steps = steps
        }
    }

    /// No network at all: what a chain the SDK cannot read counts as, never as Appodeal alone.
    public static let none = NetworkChain(steps: [])

    public let steps: [ChainStep]
    public let geo: [GeoSteps]

    public init(steps: [ChainStep], geo: [GeoSteps] = []) {
        self.steps = steps
        self.geo = geo
    }

    /// The steps for a viewer from `country` (two letters, nil when unknown); empty: no network is asked there.
    public func steps(for country: String?) -> [ChainStep] {
        guard let country, let group = geo.first(where: { $0.geos.contains(country) }) else { return steps }
        return group.steps
    }

    /// Whether some network is asked in some country.
    public var asksAnyone: Bool { !steps.isEmpty || geo.contains { !$0.steps.isEmpty } }
}

/// The viewer's country as the server saw it for the request, by which the SDK picks the chain.
public enum ViewerGeo {
    public static let header = "X-Ad-Geo"
    private static let country = Pattern("[A-Z]{2}")

    public static func parse(_ header: String?) -> String? {
        guard let value = header?.trimmed.uppercased(), country.matches(value) else { return nil }
        return value
    }
}

/// What a source of the chain said about its ad.
public enum SourceAnswer: Equatable {
    /// An ad is ready; `ecpm` in USD when the source knows its price.
    case ready(ecpm: Double?)
    case noFill
    case failed
}

/// Goes down a chain until the first source with an ad (ТЗ 5, 5.2). An error, no ad, an ad cheaper
/// than the step's floor or no answer within its timeout moves on to the next step. Each step's
/// result is told once to `onAttempt`, except the winner's: it is known when the ad is shown.
/// `onDone` is called exactly once, with the winning step or nil at the end of the chain. The whole
/// chain takes at most `maxTotalMs`: an ad must not appear long after its moment.
///
/// Not thread-safe: everything, the callbacks of `load` and `schedule` too, runs on one thread.
public final class ChainRunner {
    /// Stops something that was started; harmless when it is over.
    public typealias Stop = () -> Void
    /// Starts loading a step's ad; its `Stop` is called when the chain leaves the step without a winner.
    public typealias Load = (_ step: ChainStep, _ answer: @escaping (SourceAnswer) -> Void) -> Stop
    public typealias Schedule = (_ delayMs: Int, _ block: @escaping () -> Void) -> Stop

    private let steps: [ChainStep]
    private let load: Load
    private let schedule: Schedule
    private let nowMs: () -> Int
    private let onAttempt: (_ step: ChainStep, _ result: SourceResult, _ latencyMs: Int) -> Void
    private let onDone: (_ winner: ChainStep?) -> Void
    private let skip: (_ step: ChainStep) -> Bool
    private let isWanted: () -> Bool
    private var started = false
    private var endsAt = 0

    /// The longest a whole chain may take, as on the server.
    public static let maxTotalMs = 30_000

    /// `skip`: whether a step is passed over without asking its source, because it keeps failing (`SourceBreaker`).
    /// `isWanted`: false once nobody waits for the ad any more; the chain ends without a winner at the next answer.
    public init(steps: [ChainStep], load: @escaping Load, schedule: @escaping Schedule, nowMs: @escaping () -> Int,
                onAttempt: @escaping (ChainStep, SourceResult, Int) -> Void, onDone: @escaping (ChainStep?) -> Void,
                skip: @escaping (ChainStep) -> Bool = { _ in false }, isWanted: @escaping () -> Bool = { true }) {
        self.steps = steps
        self.load = load
        self.schedule = schedule
        self.nowMs = nowMs
        self.onAttempt = onAttempt
        self.onDone = onDone
        self.skip = skip
        self.isWanted = isWanted
    }

    /// Runs the chain; a second call does nothing. The runner lives until `onDone`.
    public func start() {
        guard !started else { return }
        started = true
        endsAt = nowMs() + Self.maxTotalMs
        run(0)
    }

    private func run(_ index: Int) {
        guard index < steps.count else {
            onDone(nil)
            return
        }
        let step = steps[index]
        if skip(step) {
            run(index + 1)
            return
        }
        let startedAt = nowMs()
        guard startedAt < endsAt else {
            onDone(nil)
            return
        }
        var stopLoading: Stop?
        var stopTimer: Stop?
        var won = false
        // Nil once the step is over. Whoever still holds the timer or the answer (the main queue keeps
        // a cancelled block for a while) then holds nothing of the chain, the app's callback in it least of all.
        var finish: ((SourceResult) -> Void)?
        finish = { result in
            finish = nil
            let stop = stopLoading
            stopTimer?()
            stopTimer = nil
            stopLoading = nil
            guard self.isWanted() else {
                stop?()
                self.onDone(nil)
                return
            }
            if result == .fill {
                won = true
                self.onDone(step)
                return
            }
            stop?()
            self.onAttempt(step, result, self.nowMs() - startedAt)
            self.run(index + 1)
        }

        stopTimer = schedule(min(step.timeoutMs, endsAt - startedAt)) { finish?(.timeout) }
        let loading = load(step) { answer in
            switch answer {
            case .ready(let ecpm): finish?(step.isBelowFloor(ecpm) ? .noFill : .fill)
            case .noFill: finish?(.noFill)
            case .failed: finish?(.error)
            }
        }
        // Answered at once, inside load: the step may be over already.
        if finish != nil { stopLoading = loading } else if !won { loading() }
    }
}
