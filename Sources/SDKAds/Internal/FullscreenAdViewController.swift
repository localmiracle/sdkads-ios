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
    private var rewarded = false
    private var deliveryId: String?
    /// The result once the ad is over; set before the dismissal starts.
    private var outcome: SDKAdsShowResult?
    private var appeared = false
    /// Counted as an SDK Ads full-screen ad on screen, from its appearance to its answer.
    private var counted = false

    init(showUrl: URL, requestId: String, revenue: HouseRevenue, placement: String, format: SlotFormat, networkAllowed: Bool, completion: @escaping (SDKAdsShowResult) -> Void) {
        self.showUrl = showUrl
        self.requestId = requestId
        self.revenue = revenue
        self.placement = placement
        self.expectingReward = format == .rewarded
        self.format = format
        self.networkAllowed = networkAllowed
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
        let created = AdWebView(allowedHost: host, events: AdEventContext(placement: placement, format: format.serverName, requestId: requestId, revenue: revenue))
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
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        // Inside the safe area, so the page's close button is never under the notch.
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        do {
            try created.load(showUrl)
        } catch {
            finishNotShown()
        }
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
        // The ad ended while the screen was still sliding in: close it now that it can be dismissed.
        if let outcome { close(with: outcome) }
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
