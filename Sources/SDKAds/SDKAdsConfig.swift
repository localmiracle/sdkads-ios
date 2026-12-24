import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Where the app's signed SDK Ads config lives and how to check it. All values are in the
/// SDK Ads admin, on the app's integration page; none of them is a secret.
public struct SDKAdsConfig: Equatable {
    /// The app's site from the store listing, where the signed config file is uploaded.
    public var publisherSite: String
    public var configId: String
    /// Ed25519 public key the config must be signed with.
    public var publicKey: String
    /// Must equal the app's bundle identifier, or the config is refused.
    public var bundleId: String
    public var edgeApex: String
    public var bannerPlacement: String?
    public var interstitialPlacement: String?
    public var rewardedPlacement: String?
    /// Appodeal app key from the SDK Ads admin, see `SDKAds.appodealAppKey`.
    public var appodealAppKey: String?
    /// Test mode (ТЗ 10.2), fixed at initialization: real ads and rules, but the server marks the
    /// traffic as test and never bills it; verbose logs are on and no `custom_ad_impression` goes
    /// to Firebase. For example `testMode: true` in debug builds only.
    public var testMode: Bool
    /// ТЗ 4.4: without a cached config (first launch offline), use the signed sdkads-config.json
    /// from the app bundle (downloaded in the SDK Ads admin) instead of treating every slot as off.
    /// A fetched or cached config always wins over it.
    public var useBundledConfig: Bool

    public init(
        publisherSite: String,
        configId: String,
        publicKey: String,
        bundleId: String,
        edgeApex: String = "sdkads.online",
        bannerPlacement: String? = nil,
        interstitialPlacement: String? = nil,
        rewardedPlacement: String? = nil,
        appodealAppKey: String? = nil,
        testMode: Bool = false,
        useBundledConfig: Bool = false
    ) {
        self.publisherSite = publisherSite
        self.configId = configId
        self.publicKey = publicKey
        self.bundleId = bundleId
        self.edgeApex = edgeApex
        self.bannerPlacement = bannerPlacement
        self.interstitialPlacement = interstitialPlacement
        self.rewardedPlacement = rewardedPlacement
        self.appodealAppKey = appodealAppKey
        self.testMode = testMode
        self.useBundledConfig = useBundledConfig
    }

    func normalized() throws -> SDKAdsConfig {
        let publicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleId = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        let apex = trimDotsAround(edgeApex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        guard !publicKey.isEmpty else { throw SDKAdsConfigError("publicKey is required") }
        guard !bundleId.isEmpty else { throw SDKAdsConfigError("bundleId is required") }
        guard !apex.isEmpty else { throw SDKAdsConfigError("edgeApex is required") }
        let configId: String
        do {
            configId = try Ids.requireConfigId(self.configId)
        } catch {
            throw SDKAdsConfigError("Invalid configId")
        }
        return SDKAdsConfig(
            publisherSite: try normalizePublisherSite(publisherSite),
            configId: configId,
            publicKey: publicKey,
            bundleId: bundleId,
            edgeApex: apex,
            bannerPlacement: nonEmpty(bannerPlacement),
            interstitialPlacement: nonEmpty(interstitialPlacement),
            rewardedPlacement: nonEmpty(rewardedPlacement),
            appodealAppKey: nonEmpty(appodealAppKey),
            testMode: testMode,
            useBundledConfig: useBundledConfig
        )
    }
}

public struct SDKAdsConfigError: Error, Equatable, CustomStringConvertible {
    public let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// `https://host` of the publisher site: HTTPS only, a real domain, no path or port.
func normalizePublisherSite(_ raw: String) throws -> String {
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if !value.contains("://") { value = "https://" + value }
    guard let url = URL(string: value), url.scheme?.lowercased() == "https" else {
        throw SDKAdsConfigError("Publisher site must be HTTPS")
    }
    guard let rawHost = url.host else { throw SDKAdsConfigError("Invalid publisher site") }
    let host = trimDotsAround(rawHost.lowercased())
    guard host.contains(".") else { throw SDKAdsConfigError("Invalid publisher domain") }
    guard host != "localhost", host != "127.0.0.1" else { throw SDKAdsConfigError("localhost cannot be a publisher site") }
    return "https://" + host
}

func nonEmpty(_ value: String?) -> String? {
    guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
}

func trimDotsAround(_ value: String) -> String {
    var text = Substring(value)
    while text.hasPrefix(".") { text = text.dropFirst() }
    while text.hasSuffix(".") { text = text.dropLast() }
    return String(text)
}
