import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Reads sdkads.json from the app bundle: the same file the SDK Ads admin gives for Android.
enum AssetConfig {
    static let fileName = "sdkads"

    static func read(bundle: Bundle = .main) -> SDKAdsConfig? {
        guard let url = bundle.url(forResource: fileName, withExtension: "json"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count <= 65_536 else {
            return nil
        }
        return parse(data)
    }

    /// Optional `"testMode": true` or `"useBundledConfig": true`; anything but a JSON boolean is
    /// ignored with a warning.
    private static func flag(_ raw: Any?, _ name: String) -> Bool {
        guard let raw, !(raw is NSNull) else { return false }
        guard let value = TestMode.configFlag(raw) else {
            Log.sdk.warning("\(name, privacy: .public) in sdkads.json must be true or false; ignored")
            return false
        }
        return value
    }

    static func parse(_ data: Data) -> SDKAdsConfig? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func text(_ key: String) -> String? { nonEmpty(root[key] as? String) }
        guard let publisherSite = text("publisherSite"),
              let configId = text("configId"),
              let publicKey = text("publicKey"),
              let bundleId = text("bundleId") else {
            return nil
        }
        return SDKAdsConfig(
            publisherSite: publisherSite,
            configId: configId,
            publicKey: publicKey,
            bundleId: bundleId,
            edgeApex: text("edgeApex") ?? "sdkads.online",
            bannerPlacement: text("bannerPlacement"),
            interstitialPlacement: text("interstitialPlacement"),
            rewardedPlacement: text("rewardedPlacement"),
            appodealAppKey: text("appodealAppKey"),
            testMode: flag(root["testMode"], "testMode"),
            useBundledConfig: flag(root["useBundledConfig"], "useBundledConfig")
        )
    }
}
