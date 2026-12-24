import UIKit

/// One ad network behind SDK Ads (ТЗ 5.1). Each network is a separate package or pod, for example
/// `SDKAdsAdMob`, so an app gets only the network SDKs it needs. The app calls nothing here: SDK Ads
/// finds the adapter in the build and asks it when a placement's chain says so.
@MainActor
public protocol SDKAdsNetworkAdapter: AnyObject {
    init()

    /// The network's name in the chain, for example "admob".
    var source: String { get }

    /// The formats this adapter can load.
    var formats: Set<SDKAdsNetworkFormat> { get }

    /// Starts the network's SDK. Called once, before the first `load`.
    func start(_ params: SDKAdsNetworkParams)

    /// Starts loading one ad of the ad unit `unitId`. The `listener` gets `networkAdDidLoad` or
    /// `networkAdDidFail` once, then what happens to the ad. `host` is the screen an embedded ad is for.
    func load(_ format: SDKAdsNetworkFormat, unitId: String, params: SDKAdsNetworkParams, host: UIViewController?, listener: SDKAdsNetworkListener) -> SDKAdsNetworkAd
}

public enum SDKAdsNetworkFormat: CaseIterable {
    case banner, mrec, native, interstitial, rewarded, appOpen
}

/// What SDK Ads knows about the request. The network's own consent sources (IAB TCF) still apply.
public struct SDKAdsNetworkParams {
    /// The SDK's test mode: only the network's test ads may be shown.
    public let testMode: Bool
    /// The user agreed to personalised ads; false also when nothing is known.
    public let personalized: Bool
    /// The user is a child (COPPA).
    public let childDirected: Bool
    /// The user opted out of the sale of their data (CCPA).
    public let saleOptOut: Bool
}

/// An ad being loaded or loaded.
@MainActor
public protocol SDKAdsNetworkAd: AnyObject {
    /// The loaded ad of an embedded format, sized by its parent; nil for a full-screen one.
    var view: UIView? { get }

    /// Shows a loaded full-screen ad over `host`.
    func show(from host: UIViewController)

    /// Frees everything, also while the ad is still loading. Nothing may reach the listener after it.
    func destroy()
}

/// What an adapter tells about its ad. Hold it weakly: SDK Ads keeps it as long as the ad is needed.
@MainActor
public protocol SDKAdsNetworkListener: AnyObject {
    func networkAdDidLoad()

    /// The ad did not load, or a loaded full-screen ad could not be shown.
    func networkAdDidFail(_ code: SDKAdsNetworkError, message: String)

    /// The ad was shown: once per impression, also for each ad a banner puts in place of the last
    /// one by itself. `revenue` is nil when the network does not tell it.
    func networkAdDidRecordImpression(_ revenue: SDKAdsNetworkRevenue?)

    func networkAdDidRecordClick()

    /// A full-screen ad left the screen.
    func networkAdDidClose()

    /// The user earned the reward of a rewarded ad.
    func networkAdDidEarnReward()
}

public enum SDKAdsNetworkError {
    /// The network answered that it has no ad.
    case noFill
    /// No connection or no answer.
    case connection
    /// The network refused the request: a wrong ad unit or app ID.
    case configuration
    case other
}

/// What one impression earned: `value` in `currency` (ISO 4217), `precision` as "exact", "estimated" and the like.
public struct SDKAdsNetworkRevenue {
    public let value: Double
    public let currency: String
    public let precision: String?

    public init(value: Double, currency: String, precision: String?) {
        self.value = value
        self.currency = currency
        self.precision = precision
    }
}
