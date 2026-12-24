import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Ads between the items of a list (ТЗ 4.1 feed placements), for a UITableView or a
/// UICollectionView. The server decides per user whether the feed has ads, in which format and
/// how often: the first ad after `first` items, then one after every `step` items. The list never
/// ends with an ad. Until the answer arrives, and when the placement is off, the list has no ads.
///
/// The app keeps its own data source and maps rows through the feed:
///
/// ```swift
/// let feed = SDKAdsFeed(placement: "match_feed")
/// feed.onAdSizeChange = { [weak tableView] _ in tableView?.performBatchUpdates(nil) }
/// feed.load { [weak tableView] hasAds in if hasAds { tableView?.reloadData() } }
///
/// func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
///     feed.numberOfRows(contentCount: items.count)
/// }
///
/// func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
///     if let ad = feed.adView(row: indexPath.row) {
///         let cell = tableView.dequeueReusableCell(withIdentifier: "ad", for: indexPath)
///         feed.embed(ad, in: cell.contentView)
///         return cell
///     }
///     let item = items[feed.contentIndex(row: indexPath.row) ?? 0]
///     ...
/// }
/// ```
///
/// Feed rows are SDK Ads only, as on Android: the server is told the network cannot take them,
/// and a row is never handed to Appodeal. Each ad row has its own `SDKAdsBannerView`, which loads
/// itself through the feed placement once it is on screen and keeps a shown ad while the row is
/// scrolled away, so scrolling back does not ask the server again. A row that leaves the screen
/// before its ad has loaded drops that load and loads again when it is back, so no impression
/// counts for an ad nobody saw. An ad row is 0 high until its ad has loaded; use self-sizing cells.
@MainActor
public final class SDKAdsFeed {
    /// Ad views kept for rows scrolled away; the oldest one off screen is dropped beyond this.
    private static let maxCachedAds = 8

    public let placement: String
    /// Gets `bannerViewDidShowAd` and `bannerViewDidNotFill` of every ad row, never
    /// `bannerView(_:handToNetworkFor:)`; find the row with `row(of:)`.
    public weak var delegate: SDKAdsBannerViewDelegate?
    /// An ad row opened (its ad loaded) or closed: lay the list out again, for example with
    /// `tableView.performBatchUpdates(nil)` or `collectionViewLayout.invalidateLayout()`.
    public var onAdSizeChange: ((_ row: Int) -> Void)?

    private var layout = FeedLayout.empty
    private var loaded = false
    private var loading = false
    private var waiting: [(Bool) -> Void] = []
    private var ads: [Int: SDKAdsBannerView] = [:]
    /// Ad ordinals, least recently asked for first.
    private var recent: [Int] = []
    private lazy var relay = FeedBannerRelay(feed: self)
    private var memoryObserver: NSObjectProtocol?

    /// `placement` is the key of a feed placement (`SDKAdsPlacement.feed`).
    public init(placement: String) {
        self.placement = placement.trimmingCharacters(in: .whitespacesAndNewlines)
        // Low memory: the ads of rows scrolled away go, with their web views; they load again
        // when their rows come back.
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dropOffscreenAds() }
        }
    }

    deinit {
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
    }

    /// True once the server has answered with a layout that has ads.
    public var hasAds: Bool { layout.hasAds }

    /// The format of the ad rows, nil until the server has answered with ads.
    public var format: SDKAdsBannerView.Format? {
        layout.hasAds ? Self.bannerFormat(layout.format) : nil
    }

    /// Asks the server once where the ads go, in the background. `completion` is called on the
    /// main thread with `hasAds`: on true, reload the list. Later calls answer from the first
    /// answer; after a failed request the next call asks again.
    public func load(geo: String = "", userId: String? = nil, completion: ((Bool) -> Void)? = nil) {
        if loaded {
            let hasAds = layout.hasAds
            DispatchQueue.main.async { completion?(hasAds) }
            return
        }
        if let completion { waiting.append(completion) }
        guard !loading else { return }
        guard let runtime = SDKAds.currentRuntime(), !placement.isEmpty else {
            Log.sdk.warning("feed \(self.placement, privacy: .public) has no ads: SDK Ads is not initialized or the key is empty")
            DispatchQueue.main.async { [weak self] in self?.answer(nil, final: false) }
            return
        }
        // The kill switch or the feed switched off in the SDK config: no ads, no request (ТЗ 4.4).
        runtime.appConfig.refreshIfStale()
        guard ConfigRules.gate(runtime.appConfig.current(), placement: placement) == .ask else {
            Log.debug("feed \(placement) has no ads: they are off in the SDK config")
            DispatchQueue.main.async { [weak self] in self?.answer(nil, final: false) }
            return
        }
        loading = true
        ViewerState.noteDevice()
        PlacementRegistrar.usedFeed(runtime: runtime, key: placement)
        let key = placement
        let pilotGroup = SDKAds.currentPilotGroup()
        Task { [weak self] in
            var answer: FeedLayout?
            var final = true
            do {
                answer = try await DeliveryClient.feed(runtime: runtime, placement: key, geo: geo, userId: userId, pilotGroup: pilotGroup)
            } catch {
                final = false
                // Positions from the SDK config while the server is away, if the feed is on for this
                // viewer; asked again at the next load.
                let config = runtime.appConfig.current()
                let forViewer = ConfigRules.audienceAllows(
                    config, placement: key, geo: ViewerGeo.parse(geo) ?? runtime.viewerGeo(), appVersion: DeliveryClient.appVersion,
                    userId: nonEmpty(userId) ?? runtime.rememberedUserId()
                )
                answer = forViewer ? config?.placements[key]?.offlineFeedLayout : nil
                Log.sdk.warning("feed request for \(key, privacy: .public) failed (\(String(describing: type(of: error)), privacy: .public)), \(answer == nil ? "the list has no ads" : "positions from the SDK config", privacy: .public)")
            }
            self?.answer(answer, final: final)
        }
    }

    /// Rows of the list for `contentCount` items, ads included.
    public func numberOfRows(contentCount: Int) -> Int {
        layout.numberOfRows(contentCount: contentCount)
    }

    public func isAd(row: Int) -> Bool {
        layout.isAd(row: row)
    }

    /// The item shown in `row`, nil for an ad row. Use it in cell and tap handlers.
    public func contentIndex(row: Int) -> Int? {
        layout.contentIndex(row: row)
    }

    /// The row that shows item `contentIndex`, for example to reload or scroll to it.
    public func row(contentIndex: Int) -> Int? {
        layout.row(contentIndex: contentIndex)
    }

    /// The row of an ad view from `adView(row:)`, nil if the feed no longer keeps it.
    public func row(of adView: SDKAdsBannerView) -> Int? {
        guard let ordinal = ads.first(where: { $0.value === adView })?.key else { return nil }
        return layout.row(adOrdinal: ordinal)
    }

    /// The ad view of an ad row, nil for a content row. The same row gets the same view again
    /// while the feed keeps it. Put it into the cell with `embed(_:in:)` or pin its edges yourself.
    public func adView(row: Int) -> SDKAdsBannerView? {
        guard let ordinal = layout.adOrdinal(row: row), let format = format else { return nil }
        recent.removeAll { $0 == ordinal }
        recent.append(ordinal)
        if let cached = ads[ordinal] { return cached }
        let view = SDKAdsBannerView()
        view.placement = placement
        view.format = format
        view.feedCell = true
        view.delegate = relay
        view.onOpenChange = { [weak self, weak view] in
            guard let self, let view, let row = self.row(of: view) else { return }
            self.onAdSizeChange?(row)
        }
        ads[ordinal] = view
        trimCache(keep: ordinal, limit: Self.maxCachedAds)
        return view
    }

    /// Puts `adView` into `container` (a cell's contentView) with its edges pinned, after taking
    /// out an ad view a reused cell still holds.
    public func embed(_ adView: SDKAdsBannerView, in container: UIView) {
        guard adView.superview !== container else { return }
        container.subviews.filter { $0 is SDKAdsBannerView }.forEach { $0.removeFromSuperview() }
        adView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(adView)
        // Just below required: until the list lays the row out again after the ad opened, the
        // cell's old height wins without a constraint conflict.
        let bottom = adView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        bottom.priority = UILayoutPriority(UILayoutPriority.required.rawValue - 1)
        NSLayoutConstraint.activate([
            adView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            adView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            adView.topAnchor.constraint(equalTo: container.topAnchor),
            bottom,
        ])
    }

    fileprivate func relayed(_ view: SDKAdsBannerView, _ event: (SDKAdsBannerViewDelegate) -> Void) {
        guard ads.values.contains(where: { $0 === view }), let delegate else { return }
        event(delegate)
    }

    /// `final`: the server's answer, kept for later loads. A layout that is not final (from the
    /// SDK config while the server is away) is used until the next load asks again.
    private func answer(_ answer: FeedLayout?, final: Bool) {
        loading = false
        if final {
            loaded = true
            layout = answer ?? .empty
            // The ad rows' creative goes into the cache before the first row is on screen.
            if layout.hasAds { SDKAds.preload(placement) }
        } else if let answer {
            layout = answer
        }
        let hasAds = layout.hasAds
        let callbacks = waiting
        waiting = []
        callbacks.forEach { $0(hasAds) }
    }

    /// Drops the ad views asked for longest ago, but never one that is on screen nor `keep`, the
    /// one just asked for: with many ad rows on screen the cache may stay above its size for a while.
    private func trimCache(keep: Int?, limit: Int) {
        var index = 0
        while ads.count > limit, index < recent.count {
            let ordinal = recent[index]
            if ordinal != keep, let view = ads[ordinal], view.window == nil {
                view.onOpenChange = nil
                view.discard()
                if view.superview != nil { view.removeFromSuperview() }
                ads[ordinal] = nil
                recent.remove(at: index)
            } else {
                index += 1
            }
        }
    }

    private func dropOffscreenAds() {
        trimCache(keep: nil, limit: 0)
    }

    private static func bannerFormat(_ serverFormat: String) -> SDKAdsBannerView.Format {
        switch serverFormat {
        case CodePlacement.bannerFormat: return .banner
        case CodePlacement.mrecFormat: return .mrec
        default: return .native
        }
    }
}

/// Hands the events of the feed's ad views to the app's delegate. A feed row is never handed to
/// the network, so there is no `bannerView(_:handToNetworkFor:)` to pass on.
@MainActor
private final class FeedBannerRelay: SDKAdsBannerViewDelegate {
    private weak var feed: SDKAdsFeed?

    init(feed: SDKAdsFeed) {
        self.feed = feed
    }

    func bannerViewDidShowAd(_ bannerView: SDKAdsBannerView) {
        feed?.relayed(bannerView) { $0.bannerViewDidShowAd(bannerView) }
    }

    func bannerViewDidNotFill(_ bannerView: SDKAdsBannerView) {
        feed?.relayed(bannerView) { $0.bannerViewDidNotFill(bannerView) }
    }
}
