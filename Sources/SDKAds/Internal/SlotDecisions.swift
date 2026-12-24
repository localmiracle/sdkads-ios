import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

@MainActor
enum SlotDecisions {
    /// What the networks answered for a slot.
    enum NetworkTake {
        case nobody
        /// The slot goes to Appodeal, which the app shows itself.
        case app
        /// A network the SDK asked itself has an ad; the SDK shows it.
        case direct(NetworkAd)
    }

    /// Longest the app waits for SDK Ads before falling back.
    static let deadline: TimeInterval = 5
    /// How often a chain looks whether Appodeal, which loads its ads by itself, has one.
    private static let appodealPollMs = 250
    private static let breaker = SourceBreaker(nowMs: elapsedMs)

    /// Asks the server what to show in `placement` and calls `onResult` on the main thread exactly
    /// once. A failed request, or no answer within `deadline`, hands the slot to the network
    /// when Appodeal can take `format`, and leaves it empty otherwise.
    ///
    /// A slot for the network goes down the placement's chain from the config (ТЗ 5): `onResult` gets
    /// the network only when a step has an ad, with `networkAd` if it is a network the SDK shows
    /// itself. If no step has one, the server is asked for a
    /// campaign instead, and without one the slot stays empty. A placement without a chain hands the
    /// slot to Appodeal at once.
    ///
    /// With `afterNetworkNoFill` the app asks again because Appodeal had no ad for a slot it was
    /// given: the answer is then a campaign or nothing, never the network. Without
    /// `networkOffered` the slot is SDK Ads only (a feed row): the server is told the network
    /// cannot take it. `extraQuery` goes into the request as is, for example trigger=1.
    /// `offlineNetworkAllowed` decides a network fallback without the server's decision (the
    /// local every-N rule of a trigger) before the network decision is recorded. A chain takes
    /// seconds: `isWanted` turns false when the slot is gone, and the chain then stops, is handed
    /// nothing and asks for no campaign. `host`: the screen the slot is on, for the networks' embedded ads.
    static func resolve(
        runtime: SdkRuntime,
        placement: String,
        format: SlotFormat,
        geo: String,
        userId: String?,
        afterNetworkNoFill: Bool,
        networkOffered: Bool = true,
        extraQuery: [(String, String)] = [],
        offlineNetworkAllowed: @escaping () -> Bool = { true },
        host: UIViewController? = nil,
        isWanted: @escaping @MainActor () -> Bool = { true },
        onResult: @escaping @MainActor (DeliveryResult) -> Void
    ) {
        SdkStatusReporter.report(runtime: runtime)
        ViewerState.noteDevice()
        PlacementRegistrar.used(runtime: runtime, key: placement, format: format)
        // The app's config (ТЗ 4.4): the kill switch or a placement switched off leaves the slot
        // empty without asking anyone. A stale config is refreshed meanwhile, never waited for.
        runtime.appConfig.refreshIfStale()
        let gate = ConfigRules.gate(runtime.appConfig.current(), placement: placement)
        guard gate == .ask else {
            Log.debug("ad request \(placement) skipped: \(gate == .killed ? "all ads are off (kill switch)" : "the placement is off in the SDK config")")
            let result = DeliveryResult(.none, requestId: SdkEvent.clientRequestId(), fromServer: false)
            DispatchQueue.main.async { onResult(result) }
            return
        }
        // Without the server's decision the network may take the slot only by the config (ТЗ 11.3),
        // the placement's own rule on countries, versions and the share of the audience included.
        let networkWithoutServer = { () -> Bool in
            guard ConfigRules.offlineNetworkAllowed(
                runtime.appConfig.current(), placement: placement, premium: ViewerState.premium(),
                geo: ViewerGeo.parse(geo) ?? runtime.viewerGeo(), appVersion: DeliveryClient.appVersion,
                userId: nonEmpty(userId) ?? runtime.rememberedUserId()
            ) else {
                Log.debug("\(placement) not handed to the networks without the server: the SDK config does not allow it")
                return false
            }
            return offlineNetworkAllowed()
        }
        let steps = chainSteps(runtime: runtime, placement: placement, geo: nil)
        let offer = afterNetworkNoFill ? NetworkOffer.afterNetworkNoFill()
            : networkOffered ? networkOffer(steps, format) : NetworkOffer.unavailable()
        // Without an answer from SDK Ads the slot only goes to the networks if one has (or may have)
        // an ad (a chain waits for it), and never for a subscriber: an ad-free user stays ad-free while
        // the server is away.
        let networkCanTake = offer.available && (steps != nil || offer.loaded != false) && !ViewerState.premium()
        let pilotGroup = SDKAds.currentPilotGroup()
        // ad_request and the SDK Ads attempt (ТЗ 9.1), logged with the answer that counts.
        let startedAt = Date()
        let clientRequestId = SdkEvent.clientRequestId()
        let chain: DebugChain = afterNetworkNoFill ? .afterNetwork : !networkOffered ? .feed : format == .appOpen ? .appOpen : .withNetwork
        let once = Once { result, attempt in
            let latencyMs = SdkEventsReporter.request(placement: placement, format: format, requestId: result.requestId, startedAt: startedAt, result: attempt)
            trace(placement: placement, format: format, chain: chain, startedAt: startedAt, result: result, attempt: attempt, latencyMs: latencyMs)
            throughChain(runtime: runtime, placement: placement, format: format, geo: geo, userId: userId, extraQuery: extraQuery, result: result, host: host, isWanted: isWanted, onResult: onResult)
        }
        let fallback = { () -> DeliveryResult in
            var decision = DeliveryDecision.fallback(networkAvailable: networkCanTake)
            if decision == .network, !networkWithoutServer() { decision = .none }
            if decision == .network {
                Log.debug("fallback to the networks for \(placement): no answer from SDK Ads")
            }
            return DeliveryResult(decision, requestId: clientRequestId, fromServer: false)
        }

        let request = Task {
            let result: DeliveryResult
            let attempt: SourceResult
            do {
                result = try await DeliveryClient.request(
                    runtime: runtime, placement: placement, format: format, clientRequestId: clientRequestId, geo: geo, userId: userId,
                    pilotGroup: pilotGroup, offer: offer, extraQuery: extraQuery,
                    runsChain: steps != nil, offlineNetworkAllowed: networkWithoutServer
                )
                attempt = !result.fromServer ? .error : result.decision == .house && result.fill != nil ? .fill : .noFill
            } catch {
                if error is CancellationError || Task.isCancelled { return }
                Log.sdk.warning("delivery request for \(placement, privacy: .public) failed (\(String(describing: type(of: error)), privacy: .public)), \(fallbackText(networkCanTake), privacy: .public)")
                attempt = (error as? URLError)?.code == .timedOut ? .timeout : .error
                result = fallback()
            }
            once.finish(result, attempt: attempt)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + deadline) {
            guard !once.done else { return }
            request.cancel()
            Log.sdk.warning("no answer for \(placement, privacy: .public) in \(Int(deadline)) s, \(fallbackText(networkCanTake), privacy: .public)")
            once.finish(fallback(), attempt: .timeout)
        }
    }

    /// The `result` that decides the slot, after the chain of networks if it goes to one.
    private static func throughChain(
        runtime: SdkRuntime,
        placement: String,
        format: SlotFormat,
        geo: String,
        userId: String?,
        extraQuery: [(String, String)],
        result: DeliveryResult,
        host: UIViewController?,
        isWanted: @escaping @MainActor () -> Bool,
        onResult: @escaping @MainActor (DeliveryResult) -> Void
    ) {
        guard result.decision == .network else {
            onResult(result)
            return
        }
        // A trigger's own format is a guess until the server names the placement's.
        let asked = SlotFormat.allCases.first { $0.serverName == result.serverFormat } ?? format
        runChain(runtime: runtime, placement: placement, format: asked, geo: result.geo, requestId: result.requestId, host: host, isWanted: isWanted) { [weak host] take in
            if case .direct(let ad) = take {
                ad.take(placement: placement, requestId: result.requestId, token: result.networkToken)
                var result = result
                result.networkAd = ad
                onResult(result)
            } else if case .app = take {
                runtime.recordNetworkDecision(placement: placement, token: result.networkToken, requestId: result.requestId, format: format)
                onResult(result)
            } else if result.fromServer, isWanted() {
                // The end of the chain (ТЗ 5.2): a campaign of ours, if the server is there to give one.
                resolve(runtime: runtime, placement: placement, format: format, geo: geo, userId: userId, afterNetworkNoFill: true, extraQuery: extraQuery, host: host, isWanted: isWanted) { stub in
                    var stub = stub
                    stub.networksAsked = true
                    onResult(stub)
                }
            } else {
                DebugState.placements.decided(placement, requestId: result.requestId, decision: "none")
                onResult(DeliveryResult(.none, requestId: result.requestId, serverFormat: result.serverFormat, fromServer: false))
            }
        }
    }

    /// Our ad for the slot could not be shown: the slot goes to the networks, as if the server had
    /// answered "network" (ТЗ 6.1). `onDone` gets who takes it, on the main thread; Appodeal's hand-off
    /// is then recorded. Our server is not asked again. `host` and `isWanted` as for `resolve`.
    static func afterAdFailed(
        runtime: SdkRuntime,
        placement: String,
        format: SlotFormat,
        requestId: String,
        host: UIViewController?,
        isWanted: @escaping @MainActor () -> Bool,
        onDone: @escaping @MainActor (NetworkTake) -> Void
    ) {
        guard networkOffer(chainSteps(runtime: runtime, placement: placement, geo: nil), format).available else {
            onDone(.nobody)
            return
        }
        runChain(runtime: runtime, placement: placement, format: format, geo: nil, requestId: requestId, host: host, isWanted: isWanted) { take in
            switch take {
            case .direct(let ad): ad.take(placement: placement, requestId: requestId, token: nil)
            case .app: runtime.recordNetworkDecision(placement: placement, token: nil, requestId: requestId, format: format)
            case .nobody: break
            }
            onDone(take)
        }
    }

    /// Loads ahead the ad of the first directly asked network in a full-screen placement's chain
    /// (ТЗ 5.2). Appodeal loads its ads by itself. Nothing for a subscriber.
    static func preload(runtime: SdkRuntime, placement: String) {
        let config = runtime.appConfig.current()
        guard let slot = config?.placements[placement], let format = SlotFormat.allCases.first(where: { $0.serverName == slot.format }), !format.embedded,
              networkStillAllowed(runtime: runtime, placement: placement) else { return }
        for step in chainSteps(runtime: runtime, placement: placement, geo: nil) ?? [] {
            guard let unit = step.unit, let source = EventSource(rawValue: step.source), DirectNetworks.canServe(step.source, format),
                  !breaker.isPaused(source: step.source, format: format.serverName, rule: config?.breaker) else { continue }
            DirectNetworks.preload(runtime: runtime, source: source, unit: unit, format: format)
            return
        }
    }

    /// What all the networks of a slot with `steps` can do.
    private static func networkOffer(_ steps: [ChainStep]?, _ format: SlotFormat) -> NetworkOffer {
        NetworkOffer.ofChain(steps, appodeal: AppodealProbe.offer(format)) { DirectNetworks.canServe($0, format) }
    }

    /// The placement's steps for `geo`, else for the country the server named last; nil without a chain.
    private static func chainSteps(runtime: SdkRuntime, placement: String, geo: String?) -> [ChainStep]? {
        runtime.appConfig.current()?.placements[placement]?.chain?.steps(for: geo ?? runtime.viewerGeo())
    }

    /// Goes down the placement's chain; `onDone` gets the network that takes the slot.
    private static func runChain(
        runtime: SdkRuntime,
        placement: String,
        format: SlotFormat,
        geo: String?,
        requestId: String,
        host: UIViewController?,
        isWanted: @escaping @MainActor () -> Bool,
        onDone: @escaping @MainActor (NetworkTake) -> Void
    ) {
        guard let steps = chainSteps(runtime: runtime, placement: placement, geo: geo) else {
            onDone(.app)
            return
        }
        let rule = runtime.appConfig.current()?.breaker
        // While the chain waits the ads may be switched off, or the user may subscribe.
        let wanted = { isWanted() && networkStillAllowed(runtime: runtime, placement: placement) }
        // A network asked twice in this chain (another floor or unit) is one failure, not two.
        var failed = Set<String>()
        // The ad of the step being asked, nil at Appodeal's: at the end it is the winner's.
        var asked: NetworkAd?
        var askedAt = 0
        ChainRunner(
            steps: steps,
            load: { [weak host] step, answer in
                askedAt = elapsedMs()
                asked = nil
                if step.source == EventSource.appodeal.rawValue { return waitForAppodeal(format: format, isWanted: wanted, answer: answer) }
                guard let unit = step.unit, let source = EventSource(rawValue: step.source), DirectNetworks.canServe(step.source, format) else {
                    answer(.failed)
                    return {}
                }
                let ad = DirectNetworks.ask(runtime: runtime, source: source, unit: unit, format: format, host: host)
                asked = ad
                ad.await(answer)
                return { ad.release() }
            },
            schedule: { delayMs, block in after(delayMs, block) },
            nowMs: elapsedMs,
            onAttempt: { step, result, latencyMs in
                let answered = result != .error && result != .timeout
                // Not the network's fault: the chain's own limit cut its time, or the app went to the background.
                let cutShort = result == .timeout && latencyMs < step.timeoutMs
                if answered || (!cutShort && UIApplication.shared.applicationState != .background && failed.insert(step.source).inserted) {
                    breaker.record(source: step.source, format: format.serverName, result: result, rule: rule)
                }
                SdkEventsReporter.chainAttempt(placement: placement, format: format, requestId: requestId, source: step.source, result: result, latencyMs: latencyMs)
            },
            onDone: { winner in
                Log.debug("\(placement): \(winner.map { "\($0.source) has an ad" } ?? "no network of the chain has an ad")")
                if let winner { breaker.record(source: winner.source, format: format.serverName, result: .fill, rule: rule) }
                guard let winner else {
                    onDone(.nobody)
                    return
                }
                guard let ad = asked else {
                    onDone(.app)
                    return
                }
                SdkEventsReporter.chainAttempt(placement: placement, format: format, requestId: requestId, source: winner.source, result: .fill, latencyMs: elapsedMs() - askedAt)
                onDone(.direct(ad))
            },
            skip: { step in
                guard breaker.isPaused(source: step.source, format: format.serverName, rule: rule) else { return false }
                // Appodeal loads by itself: an ad it already has is taken without waiting, pause or not.
                if step.source == EventSource.appodeal.rawValue, AppodealProbe.offer(format).loaded == true { return false }
                SdkEventsReporter.skipped(placement: placement, requestId: requestId, source: step.source)
                return true
            },
            isWanted: wanted
        ).start()
    }

    private static func networkStillAllowed(runtime: SdkRuntime, placement: String) -> Bool {
        let config = runtime.appConfig.current()
        return ConfigRules.gate(config, placement: placement) == .ask && !(ViewerState.premium() && config?.adFreePremium != false)
    }

    /// A clock the user cannot turn back; unlike `systemUptime` it also runs while the phone sleeps.
    private nonisolated static func elapsedMs() -> Int {
        Int(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000)
    }

    /// Appodeal loads its ads by itself: looks whether it has one until it does.
    private static func waitForAppodeal(format: SlotFormat, isWanted: @escaping () -> Bool, answer: @escaping (SourceAnswer) -> Void) -> ChainRunner.Stop {
        var stopped = false
        func poll() {
            guard !stopped else { return }
            let offer = AppodealProbe.offer(format)
            if !isWanted() {
                // The runner ends the chain itself, whatever the answer.
                answer(.noFill)
            } else if !offer.available {
                answer(.failed)
            } else if offer.loaded == false {
                _ = after(appodealPollMs, poll)
            } else {
                answer(.ready(ecpm: offer.ecpm))
            }
        }
        poll()
        return { stopped = true }
    }

    private static func after(_ delayMs: Int, _ block: @escaping () -> Void) -> ChainRunner.Stop {
        let work = DispatchWorkItem(block: block)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
        return { work.cancel() }
    }

    /// The request for the debug panel and the verbose logs.
    private static func trace(placement: String, format: SlotFormat, chain: DebugChain, startedAt: Date, result: DeliveryResult, attempt: SourceResult, latencyMs: Int) {
        let decision: String
        switch result.decision {
        case .house: decision = "house"
        case .network: decision = "network"
        case .none: decision = "none"
        }
        DebugState.placements.request(placement, format: format.serverName, chain: chain, request: DebugRequest(
            at: startedAt, requestId: result.requestId, decision: decision, fromServer: result.fromServer,
            noFillReason: result.noFillReason,
            attempts: [DebugAttempt(source: EventSource.sdkads.rawValue, result: attempt.rawValue, latencyMs: latencyMs)]
        ), continues: chain == .afterNetwork)
        Log.debug("ad request \(placement) (\(format.serverName)): \(decision)\(result.fromServer ? "" : " without the server's answer"), X-Ad-Decision \(result.decisionHeader ?? "-"), no-fill reason \(result.noFillReason ?? "-"), \(latencyMs) ms")
    }

    private static func fallbackText(_ networkAvailable: Bool) -> String {
        networkAvailable ? "handing the slot to the networks" : "leaving the slot empty: no network can take it"
    }
}

/// Calls its handler with the first result only.
@MainActor
private final class Once {
    private var handler: (@MainActor (DeliveryResult, SourceResult) -> Void)?

    init(_ handler: @escaping @MainActor (DeliveryResult, SourceResult) -> Void) {
        self.handler = handler
    }

    var done: Bool { handler == nil }

    func finish(_ result: DeliveryResult, attempt: SourceResult) {
        guard let handler else { return }
        self.handler = nil
        handler(result, attempt)
    }
}
