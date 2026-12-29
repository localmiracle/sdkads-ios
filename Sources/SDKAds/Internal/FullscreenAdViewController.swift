import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Shows an SDK Ads interstitial or rewarded ad over the whole screen.
@MainActor
final class FullscreenAdViewController: UIViewController {
    private let showUrl: URL
    private let requestId: String
    private let revenue: HouseRevenue
    private let placement: String
    private let expectingReward: Bool
    private let format: SlotFormat
    private let networkAllowed: Bool
    private var completion: ((SDKAdsShowResult) -> Void)?
    /// The app's screen the ad covers.
    weak var host: UIViewController?
    private var ad: AdWebView?
    /// An interactive ad runs in its own view, by the server's rules.
    private let playable: PlayableSpec?
    private var game: PlayableView?
    private var rewarded = false
    private var deliveryId: String?
    /// The result once the ad is over; set before the dismissal starts.
    private var outcome: SDKAdsShowResult?
    private var appeared = false
    /// Counted as an SDK Ads full-screen ad on screen, from its appearance to its answer.
    private var counted = false

    init(showUrl: URL, requestId: String, revenue: HouseRevenue, placement: String, format: SlotFormat, networkAllowed: Bool, playable: PlayableSpec?, completion: @escaping (SDKAdsShowResult) -> Void) {
        self.showUrl = showUrl
        self.requestId = requestId
        self.revenue = revenue
        self.placement = placement
        self.expectingReward = format == .rewarded
        self.format = format
        self.networkAllowed = networkAllowed
        self.playable = playable
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
        // A swipe must not close a rewarded ad before the reward.
        isModalInPresentation = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let host = showUrl.host else {
            finishNotShown()
            return
        }
        let events = AdEventContext(placement: placement, format: format.serverName, requestId: requestId, revenue: revenue)
        if let playable {
            openGame(playable, host: host, events: events)
            return
        }
        let created = AdWebView(allowedHost: host, events: events)
        ad = created
        created.onClose = { [weak self] in
            guard let self else { return }
            self.finish(.finished(rewarded: self.expectingReward && self.rewarded, deliveryId: self.deliveryId))
        }
        created.onReward = { [weak self] id in
            self?.rewarded = true
            self?.deliveryId = id
        }
        created.onLoadError = { [weak self] in
            self?.finishNotShown()
        }
        let webView = created.webView
        fill(with: webView)
        do {
            try created.load(showUrl)
        } catch {
            finishNotShown()
        }
    }

    /// Inside the safe area, so the close button is never under the notch.
    private func fill(with content: UIView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
    }

    private func openGame(_ spec: PlayableSpec, host: String, events: AdEventContext) {
        let query = URLComponents(url: showUrl, resolvingAgainstBaseURL: false)?.queryItems
        guard let sdk = SDKAds.currentRuntime(), let token = nonEmpty(query?.first(where: { $0.name == "token" })?.value) else {
            finishNotShown()
            return
        }
        deliveryId = spec.deliveryId
        let show = PlayableShows.shared.begin(sdk, placement: placement, deliveryId: spec.deliveryId, deliveryToken: token, revisionId: spec.revisionId)
        let created = PlayableView(spec: spec, show: show, allowedHost: host, events: events)
        game = created
        created.host = self
        created.onFailed = { [weak self] in self?.finishNotShown() }
        created.onFinished = { [weak self] rewarded in
            guard let self else { return }
            self.rewarded = rewarded
            self.finish(.finished(rewarded: rewarded, deliveryId: self.deliveryId))
        }
        view.backgroundColor = created.backgroundColor
        fill(with: created)
        created.open(showUrl)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !counted, completion != nil {
            counted = true
            FullscreenGate.adShown()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared = true
        game?.setOnScreen(true)
        // The ad ended while the screen was still sliding in: close it now that it can be dismissed.
        if let outcome { close(with: outcome) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        game?.setOnScreen(false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Dismissed by someone else (for example the app dismissing everything): still answer once.
        // After our own close the answer comes from its dismissal; a result that was waiting for
        // viewDidAppear, which never came, is delivered here.
        guard completion != nil, isBeingDismissed || presentingViewController == nil, outcome == nil || !appeared else { return }
        tearDown()
        deliver(outcome ?? .finished(rewarded: expectingReward && rewarded, deliveryId: deliveryId))
    }

    /// SDK Ads could not show its ad: the slot goes to the networks if one can take it, as if the
    /// server had answered "network". Not after they already had no ad for this slot. The screen
    /// closes at once; the app gets its result when the networks have answered.
    private func finishNotShown() {
        guard let answer = completion, outcome == nil else { return }
        if networkAllowed, !placement.isEmpty, let runtime = SDKAds.currentRuntime() {
            // Values, not self: the networks may answer after this screen is gone.
            completion = { [placement, format, requestId, weak host] _ in
                let startedAt = ProcessInfo.processInfo.systemUptime
                SlotDecisions.afterAdFailed(
                    runtime: runtime, placement: placement, format: format, requestId: requestId, host: host,
                    isWanted: { FullscreenGate.refusal(format: nil, host: host, checkFocus: false) == nil }
                ) { take in
                    // The networks took a while: the user may be elsewhere by now.
                    let late = ProcessInfo.processInfo.systemUptime - startedAt > 1
                    let refused = late && FullscreenGate.refusal(format: nil, host: host, checkFocus: true) != nil
                    switch take {
                    case .direct(let ad):
                        if let host, !refused { ad.show(from: host, onDone: answer) } else {
                            ad.release()
                            answer(.noFill)
                        }
                    case .app: answer(refused ? .noFill : .network(placement: placement))
                    case .nobody: answer(.noFill)
                    }
                }
            }
        }
        finish(.noFill)
    }

    /// Closes the ad, then answers: the app may present Appodeal right away from the callback.
    private func finish(_ result: SDKAdsShowResult) {
        guard completion != nil, outcome == nil else { return }
        outcome = result
        tearDown()
        // UIKit ignores a dismissal while the presentation is still running.
        if appeared { close(with: result) }
    }

    private func close(with result: SDKAdsShowResult) {
        if presentingViewController != nil {
            dismiss(animated: true) { [weak self] in self?.deliver(result) }
        } else {
            deliver(result)
        }
    }

    private func tearDown() {
        ad?.destroy()
        ad = nil
        if let game { rewarded = rewarded || game.rewarded }
        game?.destroy()
        game = nil
    }

    private func deliver(_ result: SDKAdsShowResult) {
        guard let completion else { return }
        self.completion = nil
        if counted {
            counted = false
            FullscreenGate.adGone()
        }
        completion(result)
    }
}
