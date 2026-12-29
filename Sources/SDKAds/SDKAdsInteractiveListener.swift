import Foundation

/// What the player gets for an interactive ad (a game shown by `SDKAds.showRewarded`): `amount` of
/// `type`, as set for the placement in the admin; an empty `type` when nothing is set there.
/// `id` names the reward: give it once for each id. `test`: earned in the SDK's test mode.
public struct SDKAdsReward: Equatable, Sendable {
    public let id: String
    public let type: String
    public let amount: Int
    public let test: Bool
}

/// What happens to an interactive ad, for `SDKAds.setInteractiveListener`. Every method has an empty
/// default: write the ones you need. A reward comes before `onAdClosed`.
@MainActor
public protocol SDKAdsInteractiveListener: AnyObject {
    /// The game is loaded and is about to be shown.
    func onAdLoaded(placement: String)

    /// The game could not be shown; the slot goes to the networks as usual.
    func onAdFailed(placement: String, reason: String)

    func onAdShown(placement: String)

    /// The first move in the game. It is not a click.
    func onAdInteraction(placement: String)

    /// The player went to the advertiser's site.
    func onAdClicked(placement: String)

    /// Give the player the reward and call `SDKAds.confirmReward` with its id. Also called after the ad,
    /// even at a later start of the app, when the connection was lost before the server confirmed the
    /// reward, and again with the same id until it is confirmed.
    func onUserEarnedReward(placement: String, reward: SDKAdsReward)

    /// `reason`: completed, timeout, user_skip, close_request or error.
    func onAdClosed(placement: String, reason: String)
}

public extension SDKAdsInteractiveListener {
    func onAdLoaded(placement: String) {}
    func onAdFailed(placement: String, reason: String) {}
    func onAdShown(placement: String) {}
    func onAdInteraction(placement: String) {}
    func onAdClicked(placement: String) {}
    func onUserEarnedReward(placement: String, reward: SDKAdsReward) {}
    func onAdClosed(placement: String, reason: String) {}
}
