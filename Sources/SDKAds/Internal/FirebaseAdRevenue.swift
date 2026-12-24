import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Logs every impression with its revenue to Firebase Analytics as `custom_ad_impression`
/// (ТЗ 5.4), once per impression: SDK Ads ads at the campaign's rate, keyed by their request id,
/// and the network's impressions from `reportNetworkImpression`, keyed by that call's event id.
/// Firebase is found through the Objective-C runtime; without it nothing happens. On by default,
/// never in test mode.
enum FirebaseAdRevenue {
    private static let className = "FIRAnalytics"
    private static let selectorName = "logEventWithName:parameters:"
    private typealias LogEvent = @convention(c) (AnyObject, Selector, NSString, NSDictionary?) -> Void

    private static let lock = NSLock()
    private static var enabled = true
    private static var missingLogged = false
    private static let logged = RecentKeys(capacity: 500)

    static func setEnabled(_ value: Bool) {
        lock.lock()
        enabled = value
        lock.unlock()
    }

    /// An SDK Ads impression: the page reported it shown.
    static func house(_ context: AdEventContext) {
        log(
            key: "sdkads:" + context.requestId,
            parameters: FirebaseAdImpression.parameters(
                platform: FirebaseAdImpression.sdkAdsPlatform, source: FirebaseAdImpression.sdkAdsPlatform,
                format: context.format, placement: context.placement,
                value: context.revenue.value, currency: context.revenue.currency
            )
        )
    }

    /// A network impression reported by the app; `networkName` is the name the app passed, not the
    /// normalized one of the impression. `format` is the placement's format if known.
    static func network(_ impression: NetworkImpression, networkName: String?, format: String?) {
        log(
            key: "network:" + impression.eventId,
            parameters: FirebaseAdImpression.parameters(
                platform: FirebaseAdImpression.appodealPlatform, source: FirebaseAdImpression.networkSource(networkName),
                format: format, placement: impression.placement,
                value: impression.revenue, currency: impression.currency
            )
        )
    }

    /// An impression of a network the chain asked directly, with the network's name.
    static func direct(_ impression: NetworkImpression, source: EventSource, format: SlotFormat) {
        log(
            key: "network:" + impression.eventId,
            parameters: FirebaseAdImpression.parameters(
                platform: source.title, source: source.title,
                format: format.serverName, placement: impression.placement,
                value: impression.revenue, currency: impression.currency
            )
        )
    }

    private static func log(key: String, parameters: [String: Any]) {
        lock.lock()
        let on = enabled
        lock.unlock()
        // Test traffic must not reach tROAS.
        guard on, !SDKAds.testMode(), let (target, selector, function) = logEventMethod(), logged.insert(key) else { return }
        function(target, selector, FirebaseAdImpression.eventName as NSString, parameters as NSDictionary)
    }

    /// +[FIRAnalytics logEventWithName:parameters:] if Firebase is in the app and the method has
    /// the expected signature (void, two objects).
    private static func logEventMethod() -> (AnyObject, Selector, LogEvent)? {
        let selector = NSSelectorFromString(selectorName)
        guard let cls = NSClassFromString(className), (cls as AnyObject).responds(to: selector),
              let method = class_getClassMethod(cls, selector), let encoding = method_getTypeEncoding(method),
              String(cString: encoding).filter({ !$0.isNumber }) == "v@:@@" else {
            noteMissing()
            return nil
        }
        return (cls as AnyObject, selector, unsafeBitCast(method_getImplementation(method), to: LogEvent.self))
    }

    private static func noteMissing() {
        lock.lock()
        let first = !missingLogged
        missingLogged = true
        lock.unlock()
        if first { Log.sdk.debug("Firebase Analytics is not in the app (or its API changed); custom_ad_impression is not logged") }
    }
}
