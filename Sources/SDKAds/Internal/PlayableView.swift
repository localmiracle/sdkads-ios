import UIKit
import WebKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// An interactive ad on screen (ТЗ playable 7): the game in the web view and over it the SDK's own bar
/// with the promise, the time left and the close button, which the game can neither cover nor hide.
/// Without a reward there is no promise, and the time is that until the close button.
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
    private let cross = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .large)
    private var viewability: ViewabilityTracker?
    private var clock: Timer?
    private var question: UIAlertController?
    private var observers: [NSObjectProtocol] = []
    private var lastMRAID: MRAIDSnapshot?
    private var audio: MRAIDAudio?
    private var video: MRAIDVideo?
    private var videoAccess: MRAIDVideoPolicy?
    private var appActive = UIApplication.shared.applicationState == .active
    private var adId: String?
    private var started = false
    private var shown = false
    private var over = false
    private var moved = false
    private var onScreen = false
    private var told = false
    private var impressed = false
    private(set) var rewarded = false
    private var asking = false

    init(spec: PlayableSpec, show: PlayableShows.Handle, allowedHost: String, events: AdEventContext) {
        self.spec = spec
        self.show = show
        self.allowedHost = allowedHost.lowercased()
        videoAccess = MRAIDVideoPolicy(gameURL: spec.gameUrl, allowedHost: allowedHost)
        self.events = events
        engine = PlayableEngine(spec: spec) { signal in
            MainActor.assumeIsolated { PlayableShows.shared.add(show, signal) }
        }
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // Inline video can start automatically (§8.4). Audio still requires a player gesture.
        configuration.mediaTypesRequiringUserActionForPlayback = .audio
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
        // Load in the final WebView, but never render a partially loaded interstitial (§3.1.5).
        webView.alpha = 0
        webView.backgroundColor = Self.background
        webView.addGestureRecognizer(TouchRecorder { [weak self] in
            guard let self, self.video == nil else { return }
            let now = Self.now()
            self.engine.touch(now)
            if self.lastMRAID?.visible == true { self.videoAccess?.touch(now) }
        })
        layOut()
        let center = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification, UIApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.appActive = name == UIApplication.didBecomeActiveNotification
                    if name == UIApplication.willResignActiveNotification { self?.stopVideo() }
                    self?.visibilityChanged()
                }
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
        if video != nil { stopVideo(); return }
        if shown, engine.secondsToClose(Self.now()) > 0 { return }
        if !shown || spec.reward == nil || engine.goalReached || engine.ended {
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
        case "mraidAudio":
            guard started, let enabled = body["enabled"] as? Bool, enabled != (audio != nil) else { return }
            audio = enabled ? MRAIDAudio { [weak self] in self?.visibilityChanged() } : nil
            visibilityChanged()
        case "mraidUnload":
            guard started else { return }
            if shown { finish("error") } else { fail("unloaded") }
        case "mraidVideo": playVideo(body)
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

    // MARK: MRAID native video

    private func playVideo(_ body: [String: Any]) {
        guard let id = body["id"] as? String, id.hasPrefix("video_"), (7...16).contains(id.utf8.count),
              id.utf8.dropFirst(6).allSatisfy({ (48...57).contains($0) }) else { return }
        guard shown, !engine.ended, video == nil, host != nil, snapshot().visible,
              let raw = body["url"] as? String,
              let url = videoAccess?.take(raw, now: Self.now()) else {
            say(["videoResult": id, "accepted": false])
            return
        }
        video = MRAIDVideo(id: id, url: url, allowedHost: allowedHost)
        // Hide the game from the impression tracker while the player is loading or on top.
        webView.alpha = 0
        webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        spinner.startAnimating()
        visibilityChanged()
    }

    private func updateVideo() {
        guard let video else { return }
        guard !video.finished, appActive, let host else { stopVideo(); return }
        if video.presented { return }
        guard onScreen, window != nil, host.presentedViewController == nil,
              window?.windowScene?.activationState == .foregroundActive else { stopVideo(); return }
        if video.presentIfReady(in: host, above: webView) {
            spinner.stopAnimating()
            say(["videoResult": video.requestID, "accepted": true])
        }
    }

    private func stopVideo() {
        guard let video else { return }
        let startedPlayback = video.presented
        self.video = nil
        video.stop()
        guard !over else { return }
        if !startedPlayback { say(["videoResult": video.requestID, "accepted": false]) }
        spinner.stopAnimating()
        webView.alpha = 1
        webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        visibilityChanged()
    }

    // MARK: The show

    private func begin() {
        guard !shown, !over else { return }
        shown = true
        spinner.stopAnimating()
        webView.alpha = 1
        PlayableShows.shared.tell { $0.onAdLoaded(placement: show.placement) }
        SdkEventsReporter.ad(.adLoaded, context: events, adId: nil)
        engine.show(Self.now())
        // A preloaded game can still be off screen when ready. Pause its clock in that case.
        lastMRAID = nil
        visibilityChanged()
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
        updateVideo()
        // The existing 100 ms clock also catches scrolling, clipping and modal transitions.
        visibilityChanged()
        let now = Self.now()
        for (event, decision) in engine.tick(now) {
            follow(decision.actions, closeReason: event == PlayableEngine.timeout ? "timeout" : "completed")
        }
        showTime(now)
    }

    private func showTime(_ now: Int64) {
        guard spec.reward == nil else {
            time.text = Self.clockText(engine.secondsLeft(now))
            return
        }
        let wait = engine.secondsToClose(now)
        time.text = String(wait)
        time.isHidden = wait == 0
        cross.isHidden = wait > 0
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
        closeMRAID { self.onFailed() }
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
        closeMRAID { self.onFinished(rewarded) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        visibilityChanged()
    }

    private func visibilityChanged() {
        guard started, !over else { return }
        let current = snapshot()
        if !current.visible { videoAccess?.touch(nil) }
        guard current != lastMRAID else { return }
        lastMRAID = current
        say(["mraid": current.message(sdkVersion: SDKAds.version, playVideo: videoAccess != nil)])
        if shown {
            if current.visible { engine.foreground(Self.now()) } else { engine.background(Self.now()) }
            // A game that has loaded before the screen came up starts together with its clock.
            if current.visible, !told {
                told = true
                say(["show": true])
            }
        }
    }

    private func closeMRAID(then completion: @escaping () -> Void) {
        stopVideo()
        audio = nil
        guard let lastMRAID else {
            DispatchQueue.main.async { completion() }
            return
        }
        // Give the iframe a turn to process the final postMessage before tearing down WebKit.
        // A suspended or unresponsive renderer must never trap the player in the ad.
        var pending: (() -> Void)? = completion
        func finishOnce() {
            let run = pending
            pending = nil
            run?()
        }
        webView.callAsyncJavaScript(
            "window.__sdkadsControl({mraid: snapshot}); await new Promise(resolve => setTimeout(resolve, 0));",
            arguments: ["snapshot": lastMRAID.message(sdkVersion: SDKAds.version, closed: true, playVideo: videoAccess != nil)],
            in: nil, in: .page
        ) { _ in finishOnce() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { finishOnce() }
    }

    private func snapshot() -> MRAIDSnapshot {
        let scene = window?.windowScene
        let bounds = window?.bounds ?? .zero
        let screen = scene?.screen.bounds.size ?? bounds.size
        let orientation: UIInterfaceOrientation
        if #available(iOS 16, *) {
            orientation = scene?.effectiveGeometry.interfaceOrientation ?? .unknown
        } else {
            orientation = scene?.interfaceOrientation ?? .unknown
        }
        var visible = shown && onScreen && appActive && question == nil && video == nil && host?.presentedViewController == nil
            && window != nil && (scene == nil || scene?.activationState == .foregroundActive)
        var clips: [CGRect] = []
        var ancestor: UIView? = webView
        while let view = ancestor {
            if view.isHidden || view.alpha <= 0.01 { visible = false }
            if view !== webView && (view.clipsToBounds || view is UIScrollView) {
                clips.append(view.convert(view.bounds, to: window))
            }
            ancestor = view.superview
        }
        return MRAIDSnapshot(
            frame: webView.convert(webView.bounds, to: window), window: bounds, screen: screen,
            landscape: orientation == .unknown ? bounds.width > bounds.height : orientation.isLandscape,
            clips: clips, visible: visible, outputVolume: audio?.sample(webView, active: visible)
        )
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
        goal.isHidden = spec.reward == nil
        time.textColor = .white
        time.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        if spec.reward == nil {
            // The seconds stand where the close button will appear.
            time.textAlignment = .center
            time.isHidden = true
            time.widthAnchor.constraint(equalToConstant: 50).isActive = true
        }
        time.setContentHuggingPriority(.required, for: .horizontal)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        cross.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)), for: .normal)
        cross.tintColor = .white
        cross.accessibilityLabel = text("close")
        cross.addTarget(self, action: #selector(close), for: .touchUpInside)
        let words = UIStackView(arrangedSubviews: [label, goal])
        words.axis = .vertical
        let bar = UIStackView(arrangedSubviews: [words, time, cross])
        bar.alignment = .center
        bar.spacing = 12
        // While the game loads the ad can be closed.
        if spec.reward != nil { showTime(Self.now()) }
        spinner.color = .white
        spinner.startAnimating()
        for view in [webView, bar, spinner] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            cross.widthAnchor.constraint(equalToConstant: 50),
            cross.heightAnchor.constraint(equalToConstant: 50),
            bar.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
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
        visibilityChanged()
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
