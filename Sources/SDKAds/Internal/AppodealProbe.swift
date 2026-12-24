import Foundation
import ObjectiveC
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Ad formats of SDK Ads slots, with the matching Appodeal iOS constants
/// (AppodealAdType and AppodealShowStyle in Appodeal's APDDefines.h).
///
/// An app open slot is never handed to Appodeal: it has no such ad. Its MREC and native ads live
/// in the app's own views (the MREC view, the native ad queue) and have no show style, so the SDK
/// can tell that Appodeal is initialized for them but not whether an ad is ready. Such a slot is
/// handed over with the readiness unknown; when Appodeal has nothing, the app gives the slot back
/// with `loadAfterNetworkNoFill`, like a banner.
enum SlotFormat: CaseIterable {
    case banner
    case mrec
    case native
    case interstitial
    case rewarded
    case appOpen

    /// AppodealAdTypeBanner, AppodealAdTypeMREC, AppodealAdTypeNativeAd, AppodealAdTypeInterstitial,
    /// AppodealAdTypeRewardedVideo.
    var appodealAdType: Int? {
        switch self {
        case .banner: return 1 << 2
        case .mrec: return 1 << 5
        case .native: return 1 << 3
        case .interstitial: return 1 << 0
        case .rewarded: return 1 << 4
        case .appOpen: return nil
        }
    }

    /// AppodealShowStyleBannerBottom, AppodealShowStyleInterstitial, AppodealShowStyleRewardedVideo.
    /// There is none for MREC and native ads.
    var appodealShowStyle: Int? {
        switch self {
        case .banner: return 1 << 3
        case .interstitial: return 1 << 0
        case .rewarded: return 1 << 4
        case .mrec, .native, .appOpen: return nil
        }
    }

    var name: String {
        switch self {
        case .banner: return "banner"
        case .mrec: return "mrec"
        case .native: return "native"
        case .interstitial: return "interstitial"
        case .rewarded: return "rewarded"
        case .appOpen: return "app_open"
        }
    }

    /// Format name on the server.
    var serverName: String {
        switch self {
        case .banner: return CodePlacement.bannerFormat
        case .mrec: return CodePlacement.mrecFormat
        case .native: return CodePlacement.nativeFormat
        case .interstitial: return CodePlacement.interstitialFormat
        case .rewarded: return CodePlacement.rewardedFormat
        case .appOpen: return CodePlacement.appOpenFormat
        }
    }

    var embedded: Bool { self == .banner || self == .mrec || self == .native }
}

/// Looks at Appodeal in the app without linking it: SDK Ads does not ship Appodeal and works in
/// apps that do not have it. The Appodeal class is found by name in the Objective-C runtime, the
/// iOS counterpart of Class.forName on Android. Only public class methods of Appodeal 4.4 are
/// called (Appodeal.h): isInitializedForAdType:, isReadyForShowWithStyle:, predictedEcpmForAdType:,
/// getVersion and registeredNetworkNames.
///
/// Before a method is called its type signature is checked against what this code expects, so a
/// future Appodeal that changes a method makes the SDK treat Appodeal as unable to take the slot
/// instead of crashing. Call on the main thread, like the rest of Appodeal's API.
@MainActor
enum AppodealProbe {
    private static let className = "Appodeal"

    private typealias BoolForInteger = @convention(c) (AnyObject, Selector, Int) -> ObjCBool
    private typealias DoubleForInteger = @convention(c) (AnyObject, Selector, Int) -> Double
    private typealias ObjectGetter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?

    private static let appodeal: AnyClass? = NSClassFromString(className)

    static func present() -> Bool { appodeal != nil }

    /// What Appodeal can offer for `format` right now: whether it can take the slot, whether it has
    /// an ad ready, and the eCPM it predicts for that ad. The server runs its auction on this.
    static func offer(_ format: SlotFormat) -> NetworkOffer {
        guard canServe(format), let adType = format.appodealAdType else { return .unavailable() }
        // No show style: Appodeal takes the slot, whether it has an ad ready is unknown.
        guard let style = format.appodealShowStyle else { return .ready(loaded: nil, predictedEcpm: nil) }
        let loaded = boolForInteger("isReadyForShowWithStyle:", style)
        let ecpm = loaded == true ? doubleForInteger("predictedEcpmForAdType:", adType) : nil
        return .ready(loaded: loaded, predictedEcpm: ecpm)
    }

    /// True if Appodeal is in the app and initialized for `format`, so it can take the slot.
    static func canServe(_ format: SlotFormat) -> Bool {
        guard let adType = format.appodealAdType else { return false }
        return boolForInteger("isInitializedForAdType:", adType) ?? false
    }

    /// True once Appodeal is initialized for at least one format.
    static func initializedForAny() -> Bool {
        SlotFormat.allCases.contains { canServe($0) }
    }

    static func version() -> String? {
        object("getVersion") as? String
    }

    /// Ad networks Appodeal has in this build. Empty until Appodeal is initialized.
    static func networks() -> [String] {
        guard let names = object("registeredNetworkNames") as? [Any] else { return [] }
        return names.compactMap { $0 as? String }
    }

    // MARK: Objective-C runtime

    private static func boolForInteger(_ name: String, _ argument: Int) -> Bool? {
        // BOOL is "B" (bool) on arm64 and "c" (signed char) on x86_64 Intel simulators; NSInteger is "q".
        #if arch(arm64)
        let signatures: Set<String> = ["B@:q"]
        #else
        let signatures: Set<String> = ["c@:q"]
        #endif
        guard let (target, selector, imp) = method(name, signatures: signatures) else { return nil }
        let function = unsafeBitCast(imp, to: BoolForInteger.self)
        return function(target, selector, argument).boolValue
    }

    private static func doubleForInteger(_ name: String, _ argument: Int) -> Double? {
        guard let (target, selector, imp) = method(name, signatures: ["d@:q"]) else { return nil }
        let function = unsafeBitCast(imp, to: DoubleForInteger.self)
        return function(target, selector, argument)
    }

    private static func object(_ name: String) -> AnyObject? {
        guard let (target, selector, imp) = method(name, signatures: ["@@:"]) else { return nil }
        let function = unsafeBitCast(imp, to: ObjectGetter.self)
        // Not an init/copy/new method: the result is not owned by the caller.
        return function(target, selector)?.takeUnretainedValue()
    }

    /// The class method `name` of Appodeal if its type signature, without frame offsets, is one of `signatures`.
    private static func method(_ name: String, signatures: Set<String>) -> (AnyObject, Selector, IMP)? {
        guard let cls = appodeal else { return nil }
        let selector = NSSelectorFromString(name)
        guard let method = class_getClassMethod(cls, selector) else {
            Log.sdk.warning("Appodeal has no +\(name, privacy: .public); treating it as unable to serve")
            return nil
        }
        guard let encoding = method_getTypeEncoding(method) else { return nil }
        let signature = String(cString: encoding).filter { !$0.isNumber }
        guard signatures.contains(signature) else {
            Log.sdk.warning("Appodeal +\(name, privacy: .public) has an unexpected signature \(signature, privacy: .public)")
            return nil
        }
        return (cls as AnyObject, selector, method_getImplementation(method))
    }
}
