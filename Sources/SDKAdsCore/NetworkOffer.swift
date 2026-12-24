import Foundation

/// What the SDK tells the server about the ad networks (Appodeal and the ones asked directly) for one slot.
///
/// In a placement that runs an auction the server compares `ecpm` with the bid of its best
/// campaign: the higher price takes the impression, SDK Ads keeps it on a tie. When `loaded` is
/// false Appodeal has no ad ready, so the impression stays with SDK Ads. `fallback` marks a second
/// request made after Appodeal could not show a slot it was given; the server then answers with
/// a campaign or nothing.
public struct NetworkOffer: Equatable {
    /// Same bound as the server; a larger prediction is a bug, not a price.
    public static let maxEcpmUsd = 1000.0

    /// Appodeal is in the build and initialized for the slot's ad type.
    public let available: Bool
    /// Appodeal has an ad ready for the slot's ad type; nil if unknown.
    public let loaded: Bool?
    /// eCPM in USD Appodeal predicts for its ready ad; nil if unknown.
    public let ecpm: Double?
    public let fallback: Bool

    public init(available: Bool, loaded: Bool? = nil, ecpm: Double? = nil, fallback: Bool = false) {
        self.available = available
        self.loaded = loaded
        self.ecpm = ecpm
        self.fallback = fallback
    }

    /// Query parameters for the delivery request, in a fixed order.
    public func queryParameters() -> [(name: String, value: String)] {
        var out: [(name: String, value: String)] = []
        if !available { out.append(("network_available", "0")) }
        if fallback { out.append(("network_fallback", "1")) }
        if available, let loaded { out.append(("network_loaded", loaded ? "1" : "0")) }
        if available, loaded == true, let ecpm {
            // POSIX locale: a decimal point, never a comma.
            out.append(("network_ecpm", String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), ecpm)))
        }
        return out
    }

    /// The network cannot take the slot.
    public static func unavailable() -> NetworkOffer { NetworkOffer(available: false) }

    /// The offer for a slot whose chain has `steps` (nil: no chain, only `appodeal`). `canAsk` tells
    /// which other networks have an adapter in the build that shows the slot's format. An Appodeal ad
    /// cheaper than its step's floor is as good as none. A direct network has no price before its ad
    /// is shown, so with one to ask "no ad ready" becomes "unknown".
    public static func ofChain(_ steps: [ChainStep]?, appodeal: NetworkOffer, canAsk: (_ source: String) -> Bool = { _ in false }) -> NetworkOffer {
        guard let steps else { return appodeal }
        let asked = steps.filter { $0.source == EventSource.appodeal.rawValue }
        var own = appodeal
        if asked.isEmpty {
            own = .unavailable()
        } else if appodeal.loaded == true, asked.allSatisfy({ $0.isBelowFloor(appodeal.ecpm) }) {
            own = NetworkOffer(available: appodeal.available, loaded: false)
        }
        let direct = steps.contains { $0.source != EventSource.appodeal.rawValue && canAsk($0.source) }
        return direct && own.loaded != true ? NetworkOffer(available: true) : own
    }

    /// Second request after Appodeal had no ad for a slot it was given.
    public static func afterNetworkNoFill() -> NetworkOffer { NetworkOffer(available: false, fallback: true) }

    /// An offer from what Appodeal reported. A predicted eCPM that is negative, not finite or
    /// above `maxEcpmUsd` is dropped, and so is any price when no ad is ready.
    public static func ready(loaded: Bool?, predictedEcpm: Double?) -> NetworkOffer {
        var price: Double?
        if loaded == true, let value = predictedEcpm, value.isFinite, value >= 0, value <= maxEcpmUsd {
            price = value
        }
        return NetworkOffer(available: true, loaded: loaded, ecpm: price)
    }
}
