import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// A placement in the app's code (ТЗ 4.1, 4.2): an embedded slot, a feed or a trigger point.
/// Declare every placement of the build once at startup with `SDKAds.declarePlacements(_:)`,
/// including the ones that are not switched on yet: at the first launch of each build the SDK
/// registers them on the server, and the admin lists them switched off until someone turns them
/// on. A placement key the app uses without declaring it is registered too, when it is first used.
///
/// The factories throw `CodePlacementError` for a key the server would not accept: lowercase
/// letters, digits and "_", starting with a letter, 2 to 160 characters.
public struct SDKAdsPlacement {
    public enum EmbeddedFormat: CaseIterable {
        case banner
        case mrec
        case native

        var serverName: String {
            switch self {
            case .banner: return CodePlacement.bannerFormat
            case .mrec: return CodePlacement.mrecFormat
            case .native: return CodePlacement.nativeFormat
            }
        }
    }

    public enum TriggerFormat: CaseIterable {
        case interstitial
        case rewarded
        case appOpen

        var serverName: String {
            switch self {
            case .interstitial: return CodePlacement.interstitialFormat
            case .rewarded: return CodePlacement.rewardedFormat
            case .appOpen: return CodePlacement.appOpenFormat
            }
        }

        init?(serverName: String) {
            guard let format = Self.allCases.first(where: { $0.serverName == serverName }) else { return nil }
            self = format
        }

        var slot: SlotFormat {
            switch self {
            case .interstitial: return .interstitial
            case .rewarded: return .rewarded
            case .appOpen: return .appOpen
            }
        }
    }

    let code: CodePlacement

    public var key: String { code.key }

    /// A banner slot in a screen layout (`SDKAdsBannerView`).
    public static func banner(_ key: String) throws -> SDKAdsPlacement {
        SDKAdsPlacement(code: try CodePlacement.embedded(key))
    }

    /// A slot in a screen layout (`SDKAdsBannerView`) that can take `formats`: banner, MREC
    /// 300×250, native. The admin can pick only these.
    public static func embedded(_ key: String, formats: [EmbeddedFormat]) throws -> SDKAdsPlacement {
        SDKAdsPlacement(code: try CodePlacement.embedded(key, formats: formats.map(\.serverName)))
    }

    /// A list with SDK Ads ads between its items (`SDKAdsFeed`). `formats` are the formats the
    /// ad cells may take; the admin picks one of them and where the ads go.
    public static func feed(_ key: String, formats: [EmbeddedFormat] = EmbeddedFormat.allCases) throws -> SDKAdsPlacement {
        SDKAdsPlacement(code: try CodePlacement.feed(key, formats: formats.map(\.serverName)))
    }

    /// A point of the scenario that may show a full-screen ad, for example after a match card
    /// closes. `formats` are the formats the point can show; the admin can pick only these.
    public static func trigger(_ key: String, formats: [TriggerFormat]) throws -> SDKAdsPlacement {
        SDKAdsPlacement(code: try CodePlacement.trigger(key, formats: formats.map(\.serverName)))
    }
}
