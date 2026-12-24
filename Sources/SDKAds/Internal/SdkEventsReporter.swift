import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// What the events of one shown SDK Ads ad have in common.
struct AdEventContext {
    let placement: String
    /// Server spelling, for example "Banner" or "Interstitial".
    let format: String
    let requestId: String
    /// What the impression is worth at the campaign's rate, for Firebase (ТЗ 5.4).
    let revenue: HouseRevenue
}

/// Builds the events of ТЗ 9.1 where they happen and hands them to `EventLog`.
enum SdkEventsReporter {
    /// An ad request to /api/v1/ad got its answer, or failed: ad_request at the start, then the
    /// SDK Ads attempt with its result and time. Returns that time in milliseconds.
    @discardableResult
    static func request(placement: String, format: SlotFormat, requestId: String, startedAt: Date, result: SourceResult) -> Int {
        let now = Date()
        var request = SdkEvent(kind: .adRequest, at: startedAt)
        request.requestId = requestId
        request.placement = placement
        request.format = format.serverName
        request.source = .sdkads
        EventLog.shared.record(request)
        var attempt = SdkEvent(kind: .sourceAttempt, at: now)
        attempt.requestId = requestId
        attempt.placement = placement
        attempt.format = format.serverName
        attempt.source = .sdkads
        attempt.result = result
        let latencyMs = max(0, Int((now.timeIntervalSince(startedAt) * 1000).rounded()))
        attempt.latencyMs = latencyMs
        EventLog.shared.record(attempt)
        Log.debug("source attempt \(placement): sdkads \(result.rawValue), \(latencyMs) ms")
        return latencyMs
    }

    /// A network of the placement's chain did not take the slot of `requestId`.
    static func chainAttempt(placement: String, format: SlotFormat, requestId: String, source: String, result: SourceResult, latencyMs: Int) {
        var attempt = SdkEvent(kind: .sourceAttempt, at: Date())
        attempt.requestId = requestId
        attempt.placement = placement
        attempt.format = format.serverName
        attempt.source = EventSource(rawValue: source)
        attempt.result = result
        attempt.latencyMs = latencyMs
        EventLog.shared.record(attempt)
        traceNetwork(placement: placement, requestId: requestId, source: source, result: result, latencyMs: latencyMs)
    }

    /// A network the chain passed over because it keeps failing: not an attempt, so there is no event.
    static func skipped(placement: String, requestId: String, source: String) {
        DebugState.placements.attempt(placement, requestId: requestId, attempt: DebugAttempt(source: source, result: "пропущена после ошибок", latencyMs: nil))
        Log.debug("\(placement): \(source) passed over, it keeps failing")
    }

    /// A network's answer for a slot, for the debug panel and the verbose logs.
    private static func traceNetwork(placement: String, requestId: String, source: String = EventSource.appodeal.rawValue, result: SourceResult, latencyMs: Int?) {
        DebugState.placements.attempt(placement, requestId: requestId, attempt: DebugAttempt(source: source, result: result.rawValue, latencyMs: latencyMs))
        Log.debug("source attempt \(placement): \(source) \(result.rawValue)\(latencyMs.map { ", \($0) ms" } ?? "")")
    }

    /// The slot went to the app's ad network: its no-fill or impression belongs to this request.
    static func handedToNetwork(placement: String, requestId: String, format: SlotFormat?) {
        EventLog.shared.handoffs.record(placement: placement, requestId: requestId, format: format?.serverName)
    }

    /// The app reports that the network had no ad for a slot it was handed.
    static func networkNoFill(placement: String, format: SlotFormat) {
        let now = Date()
        let handoff = EventLog.shared.handoffs.take(placement: placement, now: now)
        var attempt = SdkEvent(kind: .sourceAttempt, at: now)
        attempt.requestId = handoff?.requestId ?? SdkEvent.clientRequestId()
        attempt.placement = placement
        attempt.format = handoff?.format ?? format.serverName
        attempt.source = .appodeal
        attempt.result = .noFill
        attempt.latencyMs = handoff.flatMap { NetworkHandoffs.latencyMs($0, now: now) }
        EventLog.shared.record(attempt)
        if let requestId = attempt.requestId { traceNetwork(placement: placement, requestId: requestId, result: .noFill, latencyMs: attempt.latencyMs) }
    }

    /// An impression of the network with its revenue: the network's attempt filled, the
    /// impression and the revenue. Sent at once.
    static func networkImpression(_ impression: NetworkImpression, format: String?) {
        let now = Date()
        let handoff = EventLog.shared.handoffs.take(placement: impression.placement, now: now)
        let requestId = handoff?.requestId ?? SdkEvent.clientRequestId()
        func event(_ kind: SdkEventKind) -> SdkEvent {
            var event = SdkEvent(kind: kind, at: now)
            event.requestId = requestId
            event.placement = impression.placement
            event.format = handoff?.format ?? format
            event.source = .appodeal
            event.networkName = impression.networkName
            return event
        }
        var attempt = event(.sourceAttempt)
        attempt.result = .fill
        attempt.latencyMs = handoff.flatMap { NetworkHandoffs.latencyMs($0, now: now) }
        EventLog.shared.record(attempt)
        traceNetwork(placement: impression.placement, requestId: requestId, result: .fill, latencyMs: attempt.latencyMs)
        EventLog.shared.record(event(.impression))
        var revenue = event(.revenue)
        revenue.revenue = impression.revenue
        revenue.currency = impression.currency
        revenue.revenuePrecision = impression.precision
        EventLog.shared.record(revenue, flushNow: true)
    }

    /// What happened to a shown ad of `source`, a network the chain asked directly: click, close, reward.
    static func direct(_ kind: SdkEventKind, source: EventSource, placement: String, format: SlotFormat, requestId: String) {
        var event = SdkEvent(kind: kind, at: Date())
        event.requestId = requestId
        event.placement = placement
        event.format = format.serverName
        event.source = source
        EventLog.shared.record(event, flushNow: kind == .click)
    }

    /// An impression of a network the chain asked directly; `paid`: the network told its revenue in USD.
    static func directImpression(_ impression: NetworkImpression, source: EventSource, format: SlotFormat, requestId: String, paid: Bool) {
        direct(.impression, source: source, placement: impression.placement, format: format, requestId: requestId)
        guard paid else { return }
        var revenue = SdkEvent(kind: .revenue, at: Date())
        revenue.requestId = requestId
        revenue.placement = impression.placement
        revenue.format = format.serverName
        revenue.source = source
        revenue.revenue = impression.revenue
        revenue.currency = impression.currency
        revenue.revenuePrecision = impression.precision
        EventLog.shared.record(revenue, flushNow: true)
    }

    /// An event of a shown SDK Ads ad: from its page or the SDK's own measurement.
    static func ad(_ kind: SdkEventKind, context: AdEventContext, adId: String?, quartile: Int? = nil) {
        var event = SdkEvent(kind: kind, at: Date())
        event.requestId = context.requestId
        event.placement = context.placement
        event.format = context.format
        event.source = .sdkads
        event.adId = adId
        event.quartile = quartile
        EventLog.shared.record(event, flushNow: kind == .impression || kind == .click)
    }
}
