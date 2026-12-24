import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// The networks a chain asks without Appodeal (ТЗ 5.1): their adapters are separate packages, found
/// here by name. Full-screen ads that were loaded and not shown (a preload, an answer after its
/// step's timeout, a wrong moment) are kept for the next request of the same ad unit.
@MainActor
enum DirectNetworks {
    /// The adapters' Objective-C class names.
    private static let classNames: [EventSource: String] = [.admob: "SDKAdsAdMobAdapter"]

    private static let adapters: [EventSource: SDKAdsNetworkAdapter] = classNames.compactMapValues { name in
        guard let found = NSClassFromString(name) else { return nil }
        guard let type = found as? SDKAdsNetworkAdapter.Type else {
            Log.sdk.warning("\(name, privacy: .public) is in the app but is made for another version of SDK Ads")
            return nil
        }
        return type.init()
    }

    private static var started = Set<EventSource>()
    private static var kept: [NetworkAd] = []

    /// The networks whose adapters are in the build.
    static func present() -> [String] { adapters.keys.map(\.rawValue).sorted() }

    /// Whether `source` has an adapter in the build that shows `format`.
    static func canServe(_ source: String, _ format: SlotFormat) -> Bool {
        EventSource(rawValue: source).flatMap { adapters[$0] }?.formats.contains(format.network) == true
    }

    /// The ad of `unit` to wait for (`NetworkAd.await`): a kept one if there is any, else a new one.
    static func ask(runtime: SdkRuntime, source: EventSource, unit: String, format: SlotFormat, host: UIViewController?) -> NetworkAd {
        let expired = kept.filter(\.isExpired)
        kept.removeAll(where: \.isExpired)
        expired.forEach { $0.destroy() }
        if let index = kept.firstIndex(where: { $0.isFor(source, unit, format) }) { return kept.remove(at: index) }
        let ad = NetworkAd(runtime: runtime, source: source, unit: unit, format: format)
        start(ad, host: host)
        return ad
    }

    /// Loads the ad of `unit` ahead of its show, unless one is there or on its way.
    static func preload(runtime: SdkRuntime, source: EventSource, unit: String, format: SlotFormat) {
        ask(runtime: runtime, source: source, unit: unit, format: format, host: nil).release()
    }

    private static func start(_ ad: NetworkAd, host: UIViewController?) {
        guard let adapter = adapters[ad.source] else {
            ad.networkAdDidFail(.configuration, message: "no adapter")
            return
        }
        let consent = ViewerState.consent()
        let params = SDKAdsNetworkParams(
            testMode: ad.runtime.config.testMode,
            personalized: consent.allowsAdvertisingId(),
            childDirected: consent.childDirected,
            saleOptOut: consent.usPrivacy.map { Array($0)[2] == "Y" } ?? false
        )
        if started.insert(ad.source).inserted { adapter.start(params) }
        ad.loading = adapter.load(ad.format.network, unitId: ad.unit, params: params, host: host, listener: ad)
    }

    /// Keeps a full-screen ad for the next request; false when one of its unit is kept already.
    static func keep(_ ad: NetworkAd) -> Bool {
        guard !kept.contains(where: { $0.isFor(ad.source, ad.unit, ad.format) }) else { return false }
        kept.append(ad)
        return true
    }

    static func drop(_ ad: NetworkAd) {
        kept.removeAll { $0 === ad }
    }
}

extension SlotFormat {
    /// The slot's format for the networks' adapters.
    var network: SDKAdsNetworkFormat {
        switch self {
        case .banner: return .banner
        case .mrec: return .mrec
        case .native: return .native
        case .interstitial: return .interstitial
        case .rewarded: return .rewarded
        case .appOpen: return .appOpen
        }
    }
}

/// One ad of a directly asked network, from its request to its end. Whoever waits for it with
/// `await` either takes it with `take` and shows it, or gives it back with `release`. What happens
/// to the shown ad goes to the events, to our statistics and to Firebase (ТЗ 5.4, 9.1).
@MainActor
final class NetworkAd: SDKAdsNetworkListener {
    private struct Slot {
        let placement: String
        let requestId: String
        let token: String?
        let takenAt: Date
    }

    private enum State {
        case loading, ready, shown, over
    }

    private static let life: TimeInterval = 60 * 60
    private static let appOpenLife: TimeInterval = 4 * 60 * 60
    private static let closeGrace: TimeInterval = 1

    let runtime: SdkRuntime
    let source: EventSource
    let unit: String
    let format: SlotFormat

    /// The adapter's side of the ad; nil until its load call has returned.
    var loading: SDKAdsNetworkAd? {
        didSet { if state == .over, let loading { loading.destroy() } }
    }

    private var state = State.loading
    private var readyAt = Date.distantPast
    private var answer: ((SourceAnswer) -> Void)?
    private var slot: Slot?
    private var impressions = 0
    private var rewarded = false
    private weak var host: UIViewController?
    private var shownAt = Date.distantPast
    private var onShown: ((SDKAdsShowResult) -> Void)?

    init(runtime: SdkRuntime, source: EventSource, unit: String, format: SlotFormat) {
        self.runtime = runtime
        self.source = source
        self.unit = unit
        self.format = format
    }

    var view: UIView? { loading?.view }

    func isFor(_ source: EventSource, _ unit: String, _ format: SlotFormat) -> Bool {
        self.source == source && self.unit == unit && self.format == format
    }

    /// The networks stop paying for an ad shown too long after it was loaded.
    var isExpired: Bool {
        state == .ready && abs(readyAt.timeIntervalSinceNow) >= (format == .appOpen ? Self.appOpenLife : Self.life)
    }

    /// Calls `answer` when the ad is loaded or has failed; at once if it is loaded already.
    func await(_ answer: @escaping (SourceAnswer) -> Void) {
        // A direct network tells what an ad earns only when it is shown.
        if state == .ready { answer(.ready(ecpm: nil)) } else { self.answer = answer }
    }

    /// The slot of `requestId` gets this ad.
    func take(placement: String, requestId: String, token: String?) {
        answer = nil
        slot = Slot(placement: placement, requestId: requestId, token: token, takenAt: Date())
    }

    /// The slot does not wait for this ad or cannot show it now: a full-screen ad is kept for the next request.
    func release() {
        answer = nil
        slot = nil
        if state == .shown || state == .over { return }
        if format.embedded || isExpired || !DirectNetworks.keep(self) { destroy() }
    }

    /// The embedded ad's `view` is in the slot now.
    func shown() {
        state = .shown
    }

    /// Shows the full-screen ad over `host`; `onDone` gets the app's result once it has left the screen.
    func show(from host: UIViewController, onDone: @escaping (SDKAdsShowResult) -> Void) {
        state = .shown
        self.host = host
        shownAt = Date()
        onShown = onDone
        FullscreenGate.networkAd = self
        guard let loading else {
            networkAdDidFail(.other, message: "not loaded")
            return
        }
        loading.show(from: host)
    }

    /// The app's screen under the ad is in front again: the ad is over, even if its network never says so.
    func finishIfGone() {
        guard state == .shown, abs(shownAt.timeIntervalSinceNow) > Self.closeGrace, host?.presentedViewController == nil else { return }
        finish(.finished(rewarded: rewarded, deliveryId: nil))
    }

    func destroy() {
        state = .over
        answer = nil
        let ad = loading
        loading = nil
        ad?.destroy()
    }

    private func finish(_ result: SDKAdsShowResult) {
        if FullscreenGate.networkAd === self { FullscreenGate.networkAd = nil }
        let done = onShown
        onShown = nil
        destroy()
        done?(result)
    }

    // MARK: The adapter's calls. Queued, so none of them runs inside a call to the adapter.

    func networkAdDidLoad() {
        onMain { [self] in
            guard state == .loading else { return }
            state = .ready
            readyAt = Date()
            let waiting = answer
            answer = nil
            waiting?(.ready(ecpm: nil))
        }
    }

    func networkAdDidFail(_ code: SDKAdsNetworkError, message: String) {
        onMain { [self] in
            Log.debug("\(source.rawValue) \(format.name) failed: \(code), \(message)")
            if code == .configuration { Log.sdk.warning("\(self.source.rawValue, privacy: .public) refused ad unit \(self.unit, privacy: .public): \(message, privacy: .public)") }
            switch state {
            case .loading:
                let waiting = answer
                DirectNetworks.drop(self)
                destroy()
                waiting?(code == .noFill ? .noFill : .failed)
            case .shown where !format.embedded:
                Log.sdk.warning("\(self.source.rawValue, privacy: .public) \(self.format.name, privacy: .public) not shown: \(message, privacy: .public)")
                finish(.noFill)
            case .shown, .ready, .over:
                break
            }
        }
    }

    func networkAdDidRecordImpression(_ revenue: SDKAdsNetworkRevenue?) {
        onMain { [self] in
            guard let slot else { return }
            // A banner the network renews by itself: each impression after the first has a request of its own.
            let requestId = impressions == 0 ? slot.requestId : SdkEvent.clientRequestId()
            impressions += 1
            let usd = revenue.flatMap { $0.currency.uppercased() == "USD" ? $0 : nil }
            if let revenue, usd == nil {
                Log.sdk.warning("\(self.source.rawValue, privacy: .public) revenue in \(revenue.currency, privacy: .public) counted as 0: SDK Ads takes USD only, set it as the currency of the network's account")
            }
            let impression: NetworkImpression
            do {
                impression = try NetworkImpression.create(
                    eventId: UUID().uuidString.lowercased(),
                    placement: slot.placement,
                    deliveryToken: Date().timeIntervalSince(slot.takenAt) < NetworkTokens.defaultMaxAge ? slot.token : nil,
                    pilotGroup: SDKAds.currentPilotGroup(),
                    revenue: usd?.value ?? 0,
                    currency: "USD",
                    precision: usd?.precision,
                    network: source
                )
            } catch {
                Log.sdk.warning("\(self.source.rawValue, privacy: .public) impression dropped: \(String(describing: error), privacy: .public)")
                return
            }
            NetworkEvents.report(runtime: runtime, impression: impression)
            SdkEventsReporter.directImpression(impression, source: source, format: format, requestId: requestId, paid: usd != nil)
            if usd != nil { FirebaseAdRevenue.direct(impression, source: source, format: format) }
        }
    }

    func networkAdDidRecordClick() {
        onMain { [self] in record(.click) }
    }

    func networkAdDidEarnReward() {
        onMain { [self] in
            rewarded = true
            record(.reward)
        }
    }

    func networkAdDidClose() {
        onMain { [self] in
            guard state == .shown else { return }
            record(.close)
            finish(.finished(rewarded: rewarded, deliveryId: nil))
        }
    }

    private func record(_ kind: SdkEventKind) {
        guard let slot else { return }
        SdkEventsReporter.direct(kind, source: source, placement: slot.placement, format: format, requestId: slot.requestId)
    }

    private func onMain(_ block: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async(execute: block)
    }
}
