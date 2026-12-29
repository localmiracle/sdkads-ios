import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// What happened to a banner slot. All methods are called on the main thread.
@MainActor
public protocol SDKAdsBannerViewDelegate: AnyObject {
    /// An SDK Ads banner is on screen.
    func bannerViewDidShowAd(_ bannerView: SDKAdsBannerView)

    /// Nothing to show here; the banner slot has collapsed.
    func bannerViewDidNotFill(_ bannerView: SDKAdsBannerView)

    /// SDK Ads has no banner for this slot (or its server cannot be reached): show the app's
    /// ad network banner instead. The SDK Ads slot has collapsed. Only called when Appodeal is in
    /// the app and initialized for banners. Delegates that do not implement it get `bannerViewDidNotFill`.
    func bannerView(_ bannerView: SDKAdsBannerView, handToNetworkFor placement: String)
}

public extension SDKAdsBannerViewDelegate {
    func bannerViewDidShowAd(_ bannerView: SDKAdsBannerView) {}

    func bannerView(_ bannerView: SDKAdsBannerView, handToNetworkFor placement: String) {
        bannerViewDidNotFill(bannerView)
    }
}

/// An SDK Ads slot in a screen layout (ТЗ 4.1): a banner 50 points high, an MREC 300×250 or a
/// native card whose height follows its width. While there is no ad the slot is 0 high, so do not
/// give it a height constraint: pin its edges or width and let it size itself. The slot opens only
/// once the ad page has loaded (ТЗ 4.5), so the layout moves once, not while the ad draws itself;
/// with `reserveHeight` it never moves at all.
///
/// With `autoLoad` (on by default) the banner loads itself once it is in a window, using
/// `placement` or the banner placement from the SDK Ads config.
@MainActor
public final class SDKAdsBannerView: UIView {
    public weak var delegate: SDKAdsBannerViewDelegate?
    /// Placement key; empty means the banner placement from the SDK Ads config.
    public var placement: String = ""
    public var autoLoad = true

    /// What the slot shows unless the admin set another of these formats for its placement
    /// (ТЗ 4.3); set before the first load.
    public enum Format {
        case banner
        case mrec
        case native

        var slot: SlotFormat {
            switch self {
            case .banner: return .banner
            case .mrec: return .mrec
            case .native: return .native
            }
        }
    }

    public var format: Format = .banner {
        didSet { if format != oldValue, expanded || reserveHeight { invalidateIntrinsicContentSize() } }
    }

    /// The placement of the last load: its format in the config decides the slot's size.
    private var loadedPlacement: String?

    private static let embeddedFormats: Set<String> = [CodePlacement.bannerFormat, CodePlacement.mrecFormat, CodePlacement.nativeFormat]

    /// The format the slot shows: the one the admin set for its placement when that is a format a
    /// slot in a layout can show (ТЗ 4.3), otherwise `format` from the code.
    private var shownFormat: Format {
        guard let key = loadedPlacement, let config = SDKAds.currentRuntime()?.appConfig.current() else { return format }
        switch ConfigRules.slotFormat(config, placement: key, inCode: format.slot.serverName, allowed: Self.embeddedFormats) {
        case CodePlacement.bannerFormat: return .banner
        case CodePlacement.mrecFormat: return .mrec
        case CodePlacement.nativeFormat: return .native
        default: return format
        }
    }

    /// For a fixed place in the layout (ТЗ 4.5): the slot keeps its format's height from the start,
    /// also while it loads and when there is no ad, so nothing around it ever moves. Off by default:
    /// the slot is then 0 high until an ad has loaded.
    public var reserveHeight = false {
        didSet { if reserveHeight != oldValue { invalidateIntrinsicContentSize() } }
    }

    /// Set by `SDKAdsFeed`: a feed row. It is SDK Ads only, as on Android: the network is never
    /// offered the row nor handed it. A shown ad stays while the row is scrolled away, so scrolling
    /// back does not ask the server again; a load still under way when the row leaves the screen
    /// is dropped and made again once it is back, so no impression counts for an ad nobody saw.
    var feedCell = false

    private var ad: AdWebView?
    /// The ad in the slot when it is of a network the chain asked directly, instead of `ad`.
    private var networkAd: NetworkAd?
    private var loadSeq = 0
    private var didAutoLoad = false
    private var autoLoadWork: DispatchWorkItem?
    /// Asks for the slot again; set while an ad is shown in a placement with refresh.
    private var refresh: (() -> Void)?
    private var refreshSeconds = 0
    private var refreshWork: DispatchWorkItem?
    /// When the refresh is due; kept while it waits for the app or the row to come back.
    private var refreshDueAt: Date?
    /// From the request until the ad page has loaded (or the slot closed): the ad is not shown yet.
    private var loadPending = false
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var expanded = false {
        didSet {
            guard expanded != oldValue else { return }
            invalidateIntrinsicContentSize()
            onOpenChange?()
        }
    }
    /// Set by `SDKAdsFeed`: the slot opened or closed, so the list has to lay out the row again.
    var onOpenChange: (() -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        observeLifecycle()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        clipsToBounds = true
        observeLifecycle()
    }

    deinit {
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// A banner is not refreshed while the app is in the background (ТЗ 10.2); a refresh that
    /// fell due meanwhile runs as soon as the app is active again. Active, not "will enter
    /// foreground": during that notification the app still reports the background state.
    private func observeLifecycle() {
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelRefresh() }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            },
        ]
    }

    public override var intrinsicContentSize: CGSize {
        guard expanded || reserveHeight else { return CGSize(width: UIView.noIntrinsicMetric, height: 0) }
        // Before the first layout the screen width is used.
        let width = bounds.width > 0 ? bounds.width : (window?.bounds.width ?? 0)
        return CGSize(width: UIView.noIntrinsicMetric, height: slotHeight(width: width))
    }

    /// The height of the slot with an ad in it, for `width` points of width.
    func slotHeight(width: CGFloat) -> CGFloat {
        switch shownFormat {
        case .banner: return CGFloat(BannerSlot.height)
        case .mrec: return CGFloat(BannerSlot.mrecHeight)
        case .native: return CGFloat(BannerSlot.nativeHeight(width: Double(width), imageRatio: nativeImageRatio))
        }
    }

    /// True while the slot takes its format's height.
    var isOpen: Bool { expanded || reserveHeight }

    private var laidOutWidth: CGFloat = 0
    /// Of the native ad in the slot, or the last one: the height follows it.
    private var nativeImageRatio = BannerSlot.nativeImageRatio {
        didSet {
            if nativeImageRatio != oldValue, expanded || reserveHeight { invalidateIntrinsicContentSize() }
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // The native card's height follows its width.
        if shownFormat == .native, expanded || reserveHeight, bounds.width != laidOutWidth {
            laidOutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        // The page loads at the size it will be shown at, while the slot is still closed.
        let width = bounds.width > 0 ? bounds.width : (window?.bounds.width ?? 0)
        let frame = CGRect(x: 0, y: 0, width: width, height: max(bounds.height, slotHeight(width: width)))
        ad?.webView.frame = frame
        networkAd?.view?.frame = frame
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if feedCell {
            // A shown ad stays, its refresh waits until the row is back on screen; an ad not shown
            // yet is dropped and asked for again then.
            if window == nil {
                cancelRefresh()
                if loadPending { abandonLoad() }
            } else if didAutoLoad {
                scheduleRefresh()
            } else {
                tryAutoLoad(attempt: 0)
            }
            return
        }
        if window == nil {
            // Off screen: drop the ad, like the Android view does when it is detached.
            autoLoadWork?.cancel()
            autoLoadWork = nil
            loadSeq += 1
            didAutoLoad = false
            destroyAd()
            expanded = false
        } else {
            tryAutoLoad(attempt: 0)
        }
    }

    /// Loads a banner into this slot. Empty `placement` means `self.placement`, then the banner
    /// placement from the SDK Ads config.
    public func load(placement: String = "", geo: String = "", userId: String? = nil) {
        loadSlot(placement: placement, geo: geo, userId: userId, afterNetworkNoFill: false)
    }

    /// Loads an SDK Ads banner into a slot that was handed to the app's ad network
    /// (`bannerView(_:handToNetworkFor:)`) when that network had no banner for it, for example from
    /// Appodeal's bannerDidFailToLoadAd. The delegate then gets a shown banner or
    /// `bannerViewDidNotFill`, never the network.
    public func loadAfterNetworkNoFill(placement: String = "", geo: String = "", userId: String? = nil) {
        if let key = nonEmpty(placement) ?? nonEmpty(self.placement) ?? defaultPlacement(SDKAds.currentRuntime()) {
            loadedPlacement = key
            SdkEventsReporter.networkNoFill(placement: key, format: shownFormat.slot)
        }
        loadSlot(placement: placement, geo: geo, userId: userId, afterNetworkNoFill: true)
    }

    /// The SwiftUI slot got another key or format: the slot asks again for it.
    func placementChanged() {
        autoLoadWork?.cancel()
        autoLoadWork = nil
        loadSeq += 1
        didAutoLoad = false
        collapse()
        tryAutoLoad(attempt: 0)
    }

    /// The feed drops this cell's ad: it is far from what the user scrolls through.
    func discard() {
        autoLoadWork?.cancel()
        autoLoadWork = nil
        loadSeq += 1
        collapse()
    }

    /// A feed row left the screen before its ad was shown: the answer or the page that is still
    /// coming is ignored, and the row loads again when it is back in a window.
    private func abandonLoad() {
        autoLoadWork?.cancel()
        autoLoadWork = nil
        loadSeq += 1
        didAutoLoad = false
        collapse()
    }

    private func tryAutoLoad(attempt: Int) {
        guard autoLoad, !didAutoLoad, window != nil else { return }
        let runtime = SDKAds.currentRuntime()
        let key = nonEmpty(placement) ?? defaultPlacement(runtime)
        guard runtime != nil, let key else {
            // SDK Ads may be initializing right now: try a few more times before giving up.
            if attempt < 10 {
                let work = DispatchWorkItem { [weak self] in self?.tryAutoLoad(attempt: attempt + 1) }
                autoLoadWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
            } else {
                // No SDK Ads, so no config: the slot is off (ТЗ 4.4).
                delegate?.bannerViewDidNotFill(self)
            }
            return
        }
        didAutoLoad = true
        load(placement: key)
    }

    private func loadSlot(placement: String, geo: String, userId: String?, afterNetworkNoFill: Bool) {
        let runtime = SDKAds.currentRuntime()
        let key = nonEmpty(placement) ?? nonEmpty(self.placement) ?? defaultPlacement(runtime)
        let before = shownFormat
        loadedPlacement = key
        if shownFormat != before, expanded || reserveHeight { invalidateIntrinsicContentSize() }
        let slotFormat = shownFormat.slot
        // After the network's no fill, and in a feed row, the slot is never handed to the network.
        let houseOnly = afterNetworkNoFill || feedCell
        guard let runtime, let key else {
            // No SDK Ads or no key, so no config for the slot: it is off (ТЗ 4.4).
            collapse()
            delegate?.bannerViewDidNotFill(self)
            return
        }
        cancelRefresh()
        loadSeq += 1
        let seq = loadSeq
        loadPending = true
        SlotDecisions.resolve(
            runtime: runtime, placement: key, format: slotFormat, geo: geo, userId: userId,
            afterNetworkNoFill: afterNetworkNoFill, networkOffered: !feedCell, host: screen,
            isWanted: { [weak self] in self.map { seq == $0.loadSeq && $0.window != nil } ?? false }
        ) { [weak self] result in
            guard let self, seq == self.loadSeq else {
                result.networkAd?.release()
                return
            }
            if self.window == nil || result.decision == .none {
                result.networkAd?.release()
                self.collapse()
                self.delegate?.bannerViewDidNotFill(self)
                return
            }
            // The placement's refresh (from the admin): the slot is asked for again after that many
            // seconds on screen. The new answer may be another campaign, the network or nothing.
            // The server's header first, else the refresh in the SDK config.
            let refreshLater = {
                guard let seconds = result.refreshSeconds ?? runtime.appConfig.current()?.placements[key]?.refresh else { return }
                self.refreshSeconds = seconds
                self.refresh = { [weak self] in
                    self?.loadSlot(placement: key, geo: geo, userId: userId, afterNetworkNoFill: afterNetworkNoFill)
                }
                self.scheduleRefresh()
            }
            if let networkAd = result.networkAd {
                if self.show(networkAd) { refreshLater() }
                return
            }
            guard result.decision == .house, let fill = result.fill else {
                self.collapse()
                if houseOnly {
                    self.delegate?.bannerViewDidNotFill(self)
                } else {
                    self.delegate?.bannerView(self, handToNetworkFor: key)
                }
                return
            }
            self.show(fill, placement: key, seq: seq, networkAllowed: !houseOnly && !result.networksAsked, slotFormat: slotFormat)
            if self.ad != nil { refreshLater() }
        }
    }

    /// Plans the refresh for its due time, or at once if that has passed while the banner was
    /// off screen or the app in the background. Nothing while either is still the case.
    private func scheduleRefresh() {
        cancelRefresh()
        guard let reload = refresh, window != nil, UIApplication.shared.applicationState != .background else { return }
        let now = Date()
        let due = refreshDueAt ?? now.addingTimeInterval(TimeInterval(refreshSeconds))
        refreshDueAt = due
        let work = DispatchWorkItem { [weak self] in
            self?.refreshWork = nil
            self?.refreshDueAt = nil
            reload()
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due.timeIntervalSince(now)), execute: work)
    }

    /// Stops the timer only: the due time stays for `scheduleRefresh`.
    private func cancelRefresh() {
        refreshWork?.cancel()
        refreshWork = nil
    }

    /// The SDK Ads config names only the banner placement; other formats need their key.
    private func defaultPlacement(_ runtime: SdkRuntime?) -> String? {
        format == .banner ? runtime?.config.bannerPlacement : nil
    }

    /// The screen this slot is on.
    private var screen: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return window?.rootViewController
    }

    /// Puts the loaded ad of a directly asked network into the slot; false, and an empty slot, if it has nothing to show.
    private func show(_ network: NetworkAd) -> Bool {
        destroyAd()
        loadPending = false
        guard let view = network.view else {
            network.destroy()
            collapse()
            delegate?.bannerViewDidNotFill(self)
            return false
        }
        networkAd = network
        nativeImageRatio = BannerSlot.nativeImageRatio
        network.shown()
        addSubview(view)
        expanded = true
        setNeedsLayout()
        layoutIfNeeded()
        delegate?.bannerViewDidShowAd(self)
        return true
    }

    private func show(_ fill: AdFill, placement: String, seq: Int, networkAllowed: Bool, slotFormat: SlotFormat) {
        destroyAd()
        nativeImageRatio = fill.nativeImageRatio
        let showUrl = fill.showUrl
        guard let host = showUrl.host else {
            collapse()
            delegate?.bannerViewDidNotFill(self)
            return
        }
        let created = AdWebView(allowedHost: host, events: AdEventContext(placement: placement, format: slotFormat.serverName, requestId: fill.requestId, revenue: fill.revenue))
        ad = created
        created.onClose = { [weak self] in self?.collapse() }
        created.onLoad = { [weak self] in
            // Only now the slot opens: no empty space while the page draws itself, no jump after.
            guard let self, seq == self.loadSeq, self.ad === created else { return }
            self.loadPending = false
            self.expanded = true
            self.delegate?.bannerViewDidShowAd(self)
        }
        created.onLoadError = { [weak self] in
            // The banner page did not load: the slot goes to the networks, as the server would have sent it.
            guard let self, seq == self.loadSeq else { return }
            self.collapse()
            guard networkAllowed, let runtime = SDKAds.currentRuntime() else {
                self.delegate?.bannerViewDidNotFill(self)
                return
            }
            SlotDecisions.afterAdFailed(
                runtime: runtime, placement: placement, format: slotFormat, requestId: fill.requestId, host: self.screen,
                isWanted: { [weak self] in self.map { seq == $0.loadSeq && $0.window != nil } ?? false }
            ) { [weak self] take in
                guard let self, seq == self.loadSeq else {
                    if case .direct(let ad) = take { ad.release() }
                    return
                }
                switch take {
                case .direct(let ad): _ = self.show(ad)
                case .app: self.delegate?.bannerView(self, handToNetworkFor: placement)
                case .nobody: self.delegate?.bannerViewDidNotFill(self)
                }
            }
        }
        addSubview(created.webView)
        setNeedsLayout()
        layoutIfNeeded()
        do {
            try created.load(showUrl)
        } catch {
            collapse()
            delegate?.bannerViewDidNotFill(self)
        }
    }

    private func collapse() {
        destroyAd()
        loadPending = false
        expanded = false
    }

    private func destroyAd() {
        cancelRefresh()
        refreshDueAt = nil
        refresh = nil
        ad?.destroy()
        ad = nil
        networkAd?.view?.removeFromSuperview()
        networkAd?.destroy()
        networkAd = nil
    }
}
