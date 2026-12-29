import UIKit
import WebKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// An interactive ad on screen (ТЗ playable 7): the game in the web view and over it the SDK's own bar
/// with the promise, the time left and the close button, which the game can neither cover nor hide.
///
/// The game is somebody else's code in a frame of our page. Only messages from the page itself are
/// taken; the page says which of the game's events came from the game's own frame.
@MainActor
final class PlayableView: UIView {
    private static let tick: TimeInterval = 0.1
    private static let loadLimit: TimeInterval = 25
    /// The player does not wait longer for the server: the reward then comes later.
    private static let rewardLimit: TimeInterval = 6
    private static let earnedShown: TimeInterval = 1.2
    private static let background = UIColor(red: 0x10 / 255, green: 0x11 / 255, blue: 0x15 / 255, alpha: 1)
    private static let muted = UIColor(red: 0xB4 / 255, green: 0xB7 / 255, blue: 0xC0 / 255, alpha: 1)

    /// The game could not be shown. Called at most once, and not after `onFinished`.
    var onFailed: () -> Void = {}
    var onFinished: (_ rewarded: Bool) -> Void = { _ in }
    /// Where the question before leaving is asked.
    weak var host: UIViewController?

    private let spec: PlayableSpec
    private let show: PlayableShows.Handle
    private let allowedHost: String
    private let events: AdEventContext
    private let engine: PlayableEngine
    private let webView: WKWebView
    private let goal = UILabel()
    private let time = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private var viewability: ViewabilityTracker?
    private var clock: Timer?
    private var question: UIAlertController?
    private var observers: [NSObjectProtocol] = []
    private var adId: String?
    private var started = false
    private var shown = false
    private var over = false
    private var moved = false
    private var onScreen = false
    private var impressed = false
    private(set) var rewarded = false
    private var asking = false

    init(spec: PlayableSpec, show: PlayableShows.Handle, allowedHost: String, events: AdEventContext) {
        self.spec = spec
        self.show = show
        self.allowedHost = allowedHost.lowercased()
        self.events = events
        engine = PlayableEngine(spec: spec) { signal in
            MainActor.assumeIsolated { PlayableShows.shared.add(show, signal) }
        }
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // A game is silent until the player touches it.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(frame: .zero)
        configuration.userContentController.add(WeakPlayableHandler(self), contentWorld: .page, name: AdWebView.messageHandlerName)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = false
        webView.backgroundColor = Self.background
        webView.addGestureRecognizer(TouchRecorder { [weak self] in self?.engine.touch(Self.now()) })
        layOut()
        let center = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification, UIApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.visibilityChanged(active: name == UIApplication.didBecomeActiveNotification) }
            })
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func open(_ showUrl: URL) {
        guard isOurs(showUrl) else {
            fail("error")
            return
        }
        webView.load(URLRequest(url: showUrl, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Http.defaultTimeout))
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadLimit) { [weak self] in
            if self?.shown == false { self?.fail("load_timeout") }
        }
    }

    /// The screen of the ad has come up or has gone under another one.
    func setOnScreen(_ value: Bool) {
        onScreen = value
        visibilityChanged()
    }

    /// The screen is going away whatever the show has come to.
    func destroy() {
        if !over { finish("error") }
        clock?.invalidate()
        viewability?.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        webView.configuration.userContentController.removeScriptMessageHandler(forName: AdWebView.messageHandlerName, contentWorld: .page)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        removeFromSuperview()
    }

    /// The close button. Before the reward is earned asks first; the time stands still meanwhile.
    @objc private func close() {
        guard !over, question == nil else { return }
        if !shown || engine.goalReached || engine.ended {
            if !engine.ended { finish(engine.goalReached ? "completed" : "user_skip") }
            return
        }
        guard let host else {
            finish("user_skip")
            return
        }
        let alert = UIAlertController(title: text("leave_title"), message: text("leave_text"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: text("leave"), style: .destructive) { [weak self] _ in
            self?.question = nil
            self?.finish("user_skip")
        })
        alert.addAction(UIAlertAction(title: text("stay"), style: .cancel) { [weak self] _ in
            self?.question = nil
            self?.visibilityChanged()
        })
        question = alert
        visibilityChanged()
        host.present(alert, animated: true)
    }

    // MARK: The page

    private func isOurs(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == allowedHost && Http.hasDefaultPort(url)
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard !over, message.frameInfo.isMainFrame, origin.protocol.lowercased() == "https", origin.host.lowercased() == allowedHost,
              origin.port == 0 || origin.port == 443,
              let body = message.body as? [String: Any], body["type"] as? String == "sdkads_playable" else { return }
        switch body["event"] as? String {
        case "ready": begin()
        case "failed":
            if !shown { fail(Self.code(body["code"] as? String)) }
        case "impression": impression(body["payload"] as? [String: Any] ?? [:])
        case "signal":
            if let signal = body["signal"] as? [String: Any] { take(signal, trusted: body["trusted"] as? Bool ?? false) }
        default: break
        }
    }

    private func take(_ signal: [String: Any], trusted: Bool) {
        let name = signal["name"] as? String ?? ""
        let id = signal["event_id"] as? String ?? ""
        let version = (signal["v"] as? NSNumber)?.int64Value ?? 0
        let decision = engine.signal(Self.now(), trusted: trusted, eventId: id, name: name, payload: signal["payload"] as? [String: Any] ?? [:], version: version)
        if trusted { say(["answer": id, "accepted": decision.accepted, "reason": decision.reason ?? NSNull()]) }
        if decision.accepted, name == PlayableEngine.interaction, !moved {
            moved = true
            PlayableShows.shared.tell { $0.onAdInteraction(placement: show.placement) }
        }
        // Without the goal, only the game itself can have closed the ad.
        follow(decision.actions, closeReason: "close_request")
    }

    private func say(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        webView.evaluateJavaScript("window.__sdkadsControl(\(String(decoding: data, as: UTF8.self)))", completionHandler: nil)
    }

    // MARK: The show

    private func begin() {
        guard !shown, !over else { return }
        shown = true
        spinner.stopAnimating()
        PlayableShows.shared.tell { $0.onAdLoaded(placement: show.placement) }
        SdkEventsReporter.ad(.adLoaded, context: events, adId: nil)
        engine.show(Self.now())
        visibilityChanged()
        say(["show": true])
        PlayableShows.shared.tell { $0.onAdShown(placement: show.placement) }
        let clock = Timer(timeInterval: Self.tick, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                self.count()
            }
        }
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
        count()
    }

    private func count() {
        guard !over else { return }
        let now = Self.now()
        for (event, decision) in engine.tick(now) {
            follow(decision.actions, closeReason: event == PlayableEngine.timeout ? "timeout" : "completed")
        }
        time.text = Self.clockText(engine.secondsLeft(now))
    }

    /// Our page has counted the impression.
    private func impression(_ payload: [String: Any]) {
        guard shown, !impressed else { return }
        impressed = true
        adId = nonEmpty(payload["ad_id"] as? String)
        SdkEventsReporter.ad(.impression, context: events, adId: adId)
        FirebaseAdRevenue.house(events)
        let tracker = ViewabilityTracker(view: webView, video: false) { [events, adId] in
            SdkEventsReporter.ad(.viewableImpression, context: events, adId: adId)
        }
        viewability = tracker
        tracker.start()
    }

    private func follow(_ actions: [String], closeReason: String) {
        let closes = actions.contains("CLOSE_AD")
        if actions.contains("GRANT_REWARD") { askForReward(closes: closes) }
        if actions.contains("OPEN_URL") { openLink() }
        if closes, !actions.contains("GRANT_REWARD") {
            // After the reward was earned the time that ran out changes nothing for the player.
            finish(engine.goalReached ? "completed" : closeReason)
        }
    }

    private func askForReward(closes: Bool) {
        guard !asking else { return }
        asking = true
        goal.text = text("checking")
        time.isHidden = closes
        PlayableShows.shared.claim(show) { [weak self] answer in
            guard let self, !self.over else { return }
            self.asking = false
            if case .granted(let reward) = answer {
                self.rewarded = true
                self.goal.text = self.text("earned")
                UIAccessibility.post(notification: .announcement, argument: self.text("earned"))
                SdkEventsReporter.ad(.reward, context: self.events, adId: self.adId)
                PlayableShows.shared.give(self.show, reward)
            }
            guard closes else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + (self.rewarded ? Self.earnedShown : 0)) { [weak self] in self?.finish("completed") }
        }
        guard closes else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rewardLimit) { [weak self] in
            if self?.asking == true { self?.finish("completed") }
        }
    }

    private func openLink() {
        // Our click redirect, which counts the click and leads to the campaign's link.
        guard let link = URL(string: spec.clickUrl), isOurs(link), isSafeClickUrl(link) else { return }
        UIApplication.shared.open(link, options: [:], completionHandler: nil)
        SdkEventsReporter.ad(.click, context: events, adId: adId)
        PlayableShows.shared.tell { $0.onAdClicked(placement: show.placement) }
    }

    fileprivate func fail(_ code: String) {
        guard !over else { return }
        over = true
        clock?.invalidate()
        engine.fail(Self.now(), code: code)
        PlayableShows.shared.finish(show)
        PlayableShows.shared.tell { $0.onAdFailed(placement: show.placement, reason: code) }
        // Not from inside a WebKit callback: the handler tears this view down.
        DispatchQueue.main.async { self.onFailed() }
    }

    fileprivate func finish(_ reason: String) {
        guard !over else { return }
        over = true
        clock?.invalidate()
        PlayableShows.shared.stopWaiting(show)
        engine.close(Self.now(), reason: reason)
        PlayableShows.shared.finish(show)
        if shown { SdkEventsReporter.ad(.close, context: events, adId: adId) }
        PlayableShows.shared.tell { $0.onAdClosed(placement: show.placement, reason: reason) }
        let rewarded = rewarded
        DispatchQueue.main.async { self.onFinished(rewarded) }
    }

    private func visibilityChanged(active: Bool = UIApplication.shared.applicationState == .active) {
        guard shown, !over else { return }
        if onScreen, active, question == nil { engine.foreground(Self.now()) } else { engine.background(Self.now()) }
    }

    // MARK: The bar

    private func layOut() {
        backgroundColor = Self.background
        let label = UILabel()
        label.text = text("label")
        label.textColor = Self.muted
        label.font = .systemFont(ofSize: 11)
        goal.text = text("goal")
        goal.textColor = .white
        goal.font = .systemFont(ofSize: 14)
        goal.numberOfLines = 2
        time.text = Self.clockText(Int(spec.maxDurationMs / 1_000))
        time.textColor = .white
        time.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        time.setContentHuggingPriority(.required, for: .horizontal)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)), for: .normal)
        button.tintColor = .white
        button.accessibilityLabel = text("close")
        button.addTarget(self, action: #selector(close), for: .touchUpInside)
        let words = UIStackView(arrangedSubviews: [label, goal])
        words.axis = .vertical
        let bar = UIStackView(arrangedSubviews: [words, time, button])
        bar.alignment = .center
        bar.spacing = 12
        spinner.color = .white
        spinner.startAnimating()
        for view in [webView, bar, spinner] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 48),
            button.heightAnchor.constraint(equalToConstant: 48),
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            webView.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    private func text(_ name: String) -> String { spec.texts[name] ?? "" }

    private static func clockText(_ seconds: Int) -> String {
        "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }

    private static func code(_ raw: String?) -> String {
        guard let raw, (1...32).contains(raw.count), raw.allSatisfy({ $0 == "_" || ("a"..."z").contains($0) }) else { return "error" }
        return raw
    }

    private static func now() -> Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1_000) }
}

extension PlayableView: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Our page never leaves itself; the frame of the game is held by the page's policy.
        guard let target = navigationAction.targetFrame, let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if target.isMainFrame {
            decisionHandler(!started && isOurs(url) ? .allow : .cancel)
            return
        }
        let scheme = url.scheme?.lowercased()
        decisionHandler(scheme == "https" || scheme == "about" ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let refused = (navigationResponse.response as? HTTPURLResponse).map { $0.statusCode >= 400 } ?? false
        if refused, !shown, navigationResponse.isForMainFrame || navigationResponse.response.url?.absoluteString == spec.gameUrl {
            decisionHandler(.cancel)
            fail("game_unavailable")
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !started { fail("game_unavailable") }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if !shown { fail("game_unavailable") }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !started, !over, let url = webView.url, isOurs(url) else { return }
        started = true
        webView.evaluateJavaScript("window.__sdkadsStart()", completionHandler: nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The game has used up the memory: the app goes on without it.
        if shown { finish("error") } else { fail("renderer_gone") }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }
}

/// WKUserContentController keeps its handlers alive; this breaks the cycle with PlayableView.
private final class WeakPlayableHandler: NSObject, WKScriptMessageHandler {
    private weak var target: PlayableView?

    init(_ target: PlayableView) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            target?.receive(message)
        }
    }
}
