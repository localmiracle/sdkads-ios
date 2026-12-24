import Foundation

/// How a fullscreen slot ended.
public enum SDKAdsShowResult: Equatable {
    /// Show nothing: advertising is switched off for this placement or for the whole app (the kill
    /// switch), SDK Ads is not initialized, the screen is already gone,
    /// or SDK Ads has no campaign and Appodeal cannot take the slot (it is not in the app, not
    /// initialized for this ad type, or switched off for the app in the SDK Ads admin).
    case noFill

    /// SDK Ads showed nothing: show the app's ad network in this slot. Also returned when the
    /// SDK Ads server cannot be reached and the app's SDK config allows the network for the
    /// placement. Only returned when Appodeal is in the app and initialized for this ad type.
    /// `placement` is the SDK Ads placement key.
    case network(placement: String)

    /// The SDK Ads ad was shown and closed. Grant a reward only if `rewarded` is true.
    case finished(rewarded: Bool, deliveryId: String?)
}

/// How a trigger point (`SDKAds.trigger`) ended. A separate type from `SDKAdsShowResult`, so the
/// existing `.network(placement:)` patterns of apps keep compiling: here the result also says
/// which format the server chose for the placement.
public enum SDKAdsTriggerResult: Equatable {
    /// Nothing to show: the placement is off, its frequency limit is reached, the screen cannot
    /// take a full-screen ad now, or there is no campaign and Appodeal cannot take the slot.
    case noFill

    /// Show the app's ad network in this slot, in `format`. A trigger never hands over a rewarded
    /// slot, and Appodeal has no app open ad, so in practice this is Appodeal's interstitial.
    case network(placement: String, format: SDKAdsPlacement.TriggerFormat)

    /// The SDK Ads ad was shown in `format` and closed.
    case finished(format: SDKAdsPlacement.TriggerFormat, deliveryId: String?)

    init(_ result: SDKAdsShowResult, format: SDKAdsPlacement.TriggerFormat) {
        switch result {
        case .noFill: self = .noFill
        case .network(let placement): self = .network(placement: placement, format: format)
        case .finished(_, let deliveryId): self = .finished(format: format, deliveryId: deliveryId)
        }
    }
}
