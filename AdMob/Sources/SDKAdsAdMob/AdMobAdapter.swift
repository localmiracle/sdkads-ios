import GoogleMobileAds
import SDKAds
import UIKit

/// AdMob as a step of a placement's chain (ТЗ 5.1). SDK Ads finds this class by name when the package
/// is in the app. The app's AdMob app ID goes into its Info.plist, as Google requires.
@MainActor
@objc(SDKAdsAdMobAdapter)
public final class AdMobAdapter: NSObject, SDKAdsNetworkAdapter {
    public let source = "admob"
    public let formats = Set(SDKAdsNetworkFormat.allCases)

    private var childTagged = false
    /// Google's SDK stops the whole app when the app ID is missing, so it is not touched without one.
    private let hasAppId = (Bundle.main.object(forInfoDictionaryKey: "GADApplicationIdentifier") as? String)?.isEmpty == false

    public override init() {
        super.init()
    }

    public func start(_ params: SDKAdsNetworkParams) {
        guard hasAppId else { return }
        tagAudience(params)
        // Ads asked for meanwhile wait inside Google's SDK.
        MobileAds.shared.start()
    }

    public func load(_ format: SDKAdsNetworkFormat, unitId: String, params: SDKAdsNetworkParams, host: UIViewController?, listener: SDKAdsNetworkListener) -> SDKAdsNetworkAd {
        guard hasAppId else {
            listener.networkAdDidFail(.configuration, message: "no GADApplicationIdentifier in Info.plist")
            return NoAd()
        }
        tagAudience(params)
        let unit = params.testMode ? testUnit(format) : unitId
        let request = request(params)
        switch format {
        case .banner: return BannerAd(size: AdSizeBanner, unit: unit, request: request, host: host, listener: listener)
        case .mrec: return BannerAd(size: AdSizeMediumRectangle, unit: unit, request: request, host: host, listener: listener)
        case .native: return NativeCardAd(unit: unit, request: request, host: host, listener: listener)
        case .interstitial:
            return FullScreenAd<InterstitialAd>(listener: listener, load: { InterstitialAd.load(with: unit, request: request, completionHandler: $0) }, present: { ad, screen, _ in
                ad.present(from: screen)
            }, onPaid: { $0.paidEventHandler = $1 })
        case .rewarded:
            return FullScreenAd<RewardedAd>(listener: listener, load: { RewardedAd.load(with: unit, request: request, completionHandler: $0) }, present: { ad, screen, reward in
                ad.present(from: screen, userDidEarnRewardHandler: reward)
            }, onPaid: { $0.paidEventHandler = $1 })
        case .appOpen:
            return FullScreenAd<AppOpenAd>(listener: listener, load: { AppOpenAd.load(with: unit, request: request, completionHandler: $0) }, present: { ad, screen, _ in
                ad.present(from: screen)
            }, onPaid: { $0.paidEventHandler = $1 })
        }
    }

    /// The child tag is a setting of the whole Google SDK; the app's own one is left alone until SDK
    /// Ads has to set it. Newer versions call it `ageRestrictedTreatment`, which 13.5 does not have.
    private func tagAudience(_ params: SDKAdsNetworkParams) {
        guard params.childDirected != childTagged else { return }
        childTagged = params.childDirected
        MobileAds.shared.requestConfiguration.tagForChildDirectedTreatment = childTagged ? true : nil
    }

    private func request(_ params: SDKAdsNetworkParams) -> Request {
        let request = Request()
        var parameters: [String: String] = [:]
        if !params.personalized { parameters["npa"] = "1" }
        if params.saleOptOut { parameters["rdp"] = "1" }
        if !parameters.isEmpty {
            let extras = Extras()
            extras.additionalParameters = parameters
            request.register(extras)
        }
        return request
    }

    /// Google's demo ad units: real units must not be used for tests. https://developers.google.com/admob/ios/test-ads
    private func testUnit(_ format: SDKAdsNetworkFormat) -> String {
        let id: String
        switch format {
        case .banner, .mrec: id = "2934735716"
        case .native: id = "3986624511"
        case .interstitial: id = "4411468910"
        case .rewarded: id = "1712485313"
        case .appOpen: id = "5575463023"
        }
        return "ca-app-pub-3940256099942544/" + id
    }
}

@MainActor
private final class NoAd: SDKAdsNetworkAd {
    let view: UIView? = nil
    func show(from host: UIViewController) {}
    func destroy() {}
}

/// `paidEventHandler` rather than the newer delegate methods: 13.5, which Appodeal needs, has only it.
///
/// Google tells an impression and what it earned in two calls, in any order. SDK Ads gets one with
/// both, or without the revenue if that has not come in `revenueWait`.
@MainActor
private final class Impressions {
    private static let revenueWait: TimeInterval = 3

    private weak var listener: SDKAdsNetworkListener?
    private var waiting: DispatchWorkItem?
    private var paidAhead = false
    private var unpaid = 0

    init(_ listener: SDKAdsNetworkListener) {
        self.listener = listener
    }

    func shown() {
        if paidAhead {
            paidAhead = false
            return
        }
        end()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        waiting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.revenueWait, execute: work)
    }

    func paid(_ value: AdValue) {
        if let work = waiting {
            work.cancel()
            waiting = nil
        } else if unpaid > 0 {
            // Of an impression already told without revenue: a second one must not be counted.
            unpaid -= 1
            return
        } else {
            paidAhead = true
        }
        let precision: String
        switch value.precision {
        case .precise: precision = "exact"
        case .estimated: precision = "estimated"
        case .publisherProvided: precision = "publisher_defined"
        default: precision = "undefined"
        }
        listener?.networkAdDidRecordImpression(SDKAdsNetworkRevenue(value: value.value.doubleValue, currency: value.currencyCode, precision: precision))
    }

    /// The ad goes away, or its revenue did not come: the impression waiting for it is told now.
    func end() {
        guard let work = waiting else { return }
        work.cancel()
        waiting = nil
        unpaid += 1
        listener?.networkAdDidRecordImpression(nil)
    }
}

private extension SDKAdsNetworkListener {
    func failed(_ error: Error) {
        let error = error as NSError
        let code: SDKAdsNetworkError
        // GADErrorDomain is shared by requests and shows, whose codes do not overlap.
        switch RequestError.Code(rawValue: error.code) {
        case .noFill?: code = .noFill
        case .networkError?, .timeout?: code = .connection
        case .invalidRequest?, .invalidArgument?, .applicationIdentifierMissing?, .receivedInvalidAdString?: code = .configuration
        default: code = .other
        }
        networkAdDidFail(code, message: "\(error.code): \(error.localizedDescription)")
    }
}

@MainActor
private final class BannerAd: NSObject, SDKAdsNetworkAd, BannerViewDelegate {
    private weak var listener: SDKAdsNetworkListener?
    private let impressions: Impressions
    private let banner: BannerView
    private var loaded = false
    let view: UIView?

    init(size: AdSize, unit: String, request: Request, host: UIViewController?, listener: SDKAdsNetworkListener) {
        self.listener = listener
        impressions = Impressions(listener)
        banner = BannerView(adSize: size)
        let frame = UIView()
        view = frame
        super.init()
        banner.adUnitID = unit
        banner.rootViewController = host
        banner.delegate = self
        banner.paidEventHandler = { [weak impressions] value in
            DispatchQueue.main.async { impressions?.paid(value) }
        }
        // In the middle of the slot.
        banner.translatesAutoresizingMaskIntoConstraints = false
        frame.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            banner.centerYAnchor.constraint(equalTo: frame.centerYAnchor),
        ])
        banner.load(request)
    }

    func show(from host: UIViewController) {}

    func destroy() {
        impressions.end()
        listener = nil
        banner.delegate = nil
        banner.paidEventHandler = nil
        banner.removeFromSuperview()
    }

    func bannerViewDidReceiveAd(_ bannerView: BannerView) {
        // Again for every ad of a unit that refreshes itself in AdMob.
        if !loaded { listener?.networkAdDidLoad() }
        loaded = true
    }

    func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
        // Later it is only a refresh that failed: the last ad stays.
        if !loaded { listener?.failed(error) }
    }

    func bannerViewDidRecordImpression(_ bannerView: BannerView) { impressions.shown() }
    func bannerViewDidRecordClick(_ bannerView: BannerView) { listener?.networkAdDidRecordClick() }
}

@MainActor
private final class NativeCardAd: NSObject, SDKAdsNetworkAd, NativeAdLoaderDelegate, NativeAdDelegate {
    private weak var listener: SDKAdsNetworkListener?
    private weak var host: UIViewController?
    private let impressions: Impressions
    private let loader: AdLoader
    private var ad: NativeAd?
    private(set) var view: UIView?

    init(unit: String, request: Request, host: UIViewController?, listener: SDKAdsNetworkListener) {
        self.listener = listener
        self.host = host
        impressions = Impressions(listener)
        loader = AdLoader(adUnitID: unit, rootViewController: host, adTypes: [.native], options: nil)
        super.init()
        loader.delegate = self
        loader.load(request)
    }

    func show(from host: UIViewController) {}

    func destroy() {
        impressions.end()
        listener = nil
        loader.delegate = nil
        ad?.delegate = nil
        ad?.paidEventHandler = nil
        (view as? NativeAdView)?.nativeAd = nil
        ad = nil
    }

    func adLoader(_ adLoader: AdLoader, didReceive nativeAd: NativeAd) {
        ad = nativeAd
        nativeAd.delegate = self
        nativeAd.rootViewController = host
        nativeAd.paidEventHandler = { [weak impressions] value in
            DispatchQueue.main.async { impressions?.paid(value) }
        }
        view = NativeCard.make(nativeAd)
        listener?.networkAdDidLoad()
    }

    func adLoader(_ adLoader: AdLoader, didFailToReceiveAdWithError error: Error) { listener?.failed(error) }
    func nativeAdDidRecordImpression(_ nativeAd: NativeAd) { impressions.shown() }
    func nativeAdDidRecordClick(_ nativeAd: NativeAd) { listener?.networkAdDidRecordClick() }
}

/// What the full-screen formats share: the loaded ad of type `Ad` and its events.
@MainActor
private final class FullScreenAd<Ad: FullScreenPresentingAd>: NSObject, SDKAdsNetworkAd, FullScreenContentDelegate {
    private weak var listener: SDKAdsNetworkListener?
    private let impressions: Impressions
    private let present: (Ad, UIViewController, _ reward: @escaping () -> Void) -> Void
    private let onPaid: (Ad, ((AdValue) -> Void)?) -> Void
    private var ad: Ad?
    let view: UIView? = nil

    init(
        listener: SDKAdsNetworkListener,
        load: (@escaping @Sendable (Ad?, Error?) -> Void) -> Void,
        present: @escaping (Ad, UIViewController, _ reward: @escaping () -> Void) -> Void,
        onPaid: @escaping (Ad, ((AdValue) -> Void)?) -> Void
    ) {
        self.listener = listener
        self.present = present
        self.onPaid = onPaid
        impressions = Impressions(listener)
        super.init()
        load { [weak self] ad, error in
            DispatchQueue.main.async { self?.answered(ad, error) }
        }
    }

    private func answered(_ ad: Ad?, _ error: Error?) {
        guard let ad else {
            if let error { listener?.failed(error) } else { listener?.networkAdDidFail(.other, message: "no ad and no error") }
            return
        }
        self.ad = ad
        ad.fullScreenContentDelegate = self
        onPaid(ad) { [weak impressions] value in
            DispatchQueue.main.async { impressions?.paid(value) }
        }
        listener?.networkAdDidLoad()
    }

    func show(from host: UIViewController) {
        guard let ad else {
            listener?.networkAdDidFail(.other, message: "not loaded")
            return
        }
        present(ad, host) { [weak self] in self?.listener?.networkAdDidEarnReward() }
    }

    func destroy() {
        impressions.end()
        listener = nil
        ad?.fullScreenContentDelegate = nil
        if let ad { onPaid(ad, nil) }
        ad = nil
    }

    func adDidRecordImpression(_ ad: FullScreenPresentingAd) { impressions.shown() }
    func adDidRecordClick(_ ad: FullScreenPresentingAd) { listener?.networkAdDidRecordClick() }
    func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) { listener?.networkAdDidClose() }
    func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        let error = error as NSError
        listener?.networkAdDidFail(.other, message: "\(error.code): \(error.localizedDescription)")
    }
}
