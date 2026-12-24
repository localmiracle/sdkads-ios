import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Shows one SDK Ads ad page in a WKWebView and turns the page's messages into callbacks.
///
/// The page (backend renderer) posts its events to `window.webkit.messageHandlers.sdkAds`.
/// Only messages from the top frame of the delivery host are accepted, so a cross-origin iframe
/// cannot post them. An HTML creative is rendered in a same-origin iframe, though, and its scripts
/// can reach the handler through `parent`. So the SDK does not rely on the page alone: a link is
/// opened and the ad is closed only right after the user really touched the ad. The page itself
/// stays on the delivery host: any other navigation of the top frame is stopped, and a link the
/// user tapped opens in the system browser (or the App Store) instead.
@MainActor
final class AdWebView: NSObject {
    static let messageHandlerName = "sdkAds"

    let webView: WKWebView
    var onClose: () -> Void = {}
    var onReward: (_ deliveryId: String?) -> Void = { _ in }
    /// The ad page itself could not be loaded (no connection, server error, web process gone),
    /// so nothing was shown. Called at most once.
    var onLoadError: () -> Void = {}
    /// The ad page has loaded, so the slot can take its place on screen. Called at most once.
    var onLoad: () -> Void = {}

    private let allowedHost: String
    /// For the SDK events of this ad (ТЗ 9.1); nil logs none.
    private let events: AdEventContext?
    private var impressionLogged = false
    private var quartilesLogged = Set<Int>()
    private var viewability: ViewabilityTracker?
    private var destroyed = false
    private var loadFailed = false
    // Set once the ad page has loaded: later errors must not take the slot away from a shown ad.
    private var pageShown = false
    /// When the user last touched the ad (system uptime). Clicks and closes need a recent touch.
    private var lastTouch: TimeInterval = -.infinity
    private static let touchWindow: TimeInterval = 2

    init(allowedHost: String, events: AdEventContext?) {
        self.allowedHost = allowedHost.lowercased()
        self.events = events
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        // Cached creatives (ТЗ 10.2): the page asks for them by this scheme, see `load`.
        configuration.setURLSchemeHandler(CreativeSchemeHandler.shared, forURLScheme: CreativeCachePolicy.scheme)
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(WeakMessageHandler(self), contentWorld: .page, name: Self.messageHandlerName)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.addGestureRecognizer(TouchRecorder { [weak self] in
            self?.lastTouch = ProcessInfo.processInfo.systemUptime
        })
    }

    private var touchedRecently: Bool {
        ProcessInfo.processInfo.systemUptime - lastTouch <= Self.touchWindow
    }

    func load(_ showUrl: URL) throws {
        guard isAllowed(showUrl) else { throw HttpError.unexpectedHost }
        webView.load(URLRequest(url: Self.withCreativeScheme(showUrl), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Http.defaultTimeout))
    }

    /// Tells the ad page that this SDK serves cached creatives at `sdkads-creative://<sha256>`;
    /// the page then points its image or video there, with the https URL as the fallback.
    private static func withCreativeScheme(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let parameter = CreativeCachePolicy.renderQuery
        guard components.queryItems?.contains(where: { $0.name == parameter.name }) != true else { return url }
        // Appended as text: re-encoding the query would change how the server reads the token.
        let pair = QueryString.encode([(parameter.name, parameter.value)])
        components.percentEncodedQuery = components.percentEncodedQuery.map { $0.isEmpty ? pair : $0 + "&" + pair } ?? pair
        return components.url ?? url
    }

    func destroy() {
        guard !destroyed else { return }
        destroyed = true
        viewability?.stop()
        viewability = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName, contentWorld: .page)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }

    private func isAllowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == allowedHost && Http.hasDefaultPort(url)
    }

    private func failLoad() {
        guard !destroyed, !loadFailed, !pageShown else { return }
        loadFailed = true
        // Not from inside the WebKit callback: the handler may tear this web view down.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.destroyed else { return }
            self.onLoadError()
        }
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard !destroyed else { return }
        let origin = message.frameInfo.securityOrigin
        // WebKit reports the default port as 0.
        guard message.frameInfo.isMainFrame, origin.protocol.lowercased() == "https", origin.host.lowercased() == allowedHost,
              origin.port == 0 || origin.port == 443 else {
            Log.sdk.warning("ignored an ad page message from another frame or origin")
            return
        }
        guard let payload = Self.payload(message.body),
              let type = payload["type"] as? String, type == "sdkads_event" || type == "relay_ads_event",
              let event = payload["event"] as? String else {
            return
        }
        logEvent(event, payload: payload)
        switch event {
        case "click":
            if let metadata = payload["metadata"] as? [String: Any],
               let raw = metadata["click_url"] as? String,
               let url = URL(string: raw), isSafeClickUrl(url) {
                openExternal(url)
            }
        case "reward_complete":
            onReward(nonEmpty(payload["delivery_id"] as? String))
        case "close":
            // The page closes only from its close button; without a touch it is not the user.
            guard touchedRecently else {
                Log.sdk.warning("ignored a close from the ad page without a user touch")
                return
            }
            onClose()
        default:
            break
        }
    }

    /// The SDK event of a page message: impression (then the viewability measurement), click and
    /// close only right after a user touch, reward, video quartiles once each.
    private func logEvent(_ event: String, payload: [String: Any]) {
        guard let events else { return }
        let adId = payload["ad_id"] as? String
        switch event {
        case "impression":
            guard !impressionLogged else { return }
            impressionLogged = true
            SdkEventsReporter.ad(.impression, context: events, adId: adId)
            FirebaseAdRevenue.house(events)
            let tracker = ViewabilityTracker(view: webView, video: payload["media"] as? String == "video") {
                SdkEventsReporter.ad(.viewableImpression, context: events, adId: adId)
            }
            viewability = tracker
            tracker.start()
        case "click":
            if touchedRecently { SdkEventsReporter.ad(.click, context: events, adId: adId) }
        case "close":
            if touchedRecently { SdkEventsReporter.ad(.close, context: events, adId: adId) }
        case "reward_complete":
            SdkEventsReporter.ad(.reward, context: events, adId: adId)
        case "video_quartile":
            guard let metadata = payload["metadata"] as? [String: Any], let quartile = (metadata["quartile"] as? NSNumber)?.intValue,
                  [25, 50, 75, 100].contains(quartile), quartilesLogged.insert(quartile).inserted else { return }
            SdkEventsReporter.ad(.videoQuartile, context: events, adId: adId, quartile: quartile)
        default:
            break
        }
    }

    /// The page posts an object; an older page may post its JSON text.
    private static func payload(_ body: Any) -> [String: Any]? {
        if let object = body as? [String: Any] { return object }
        guard let text = body as? String, text.utf8.count <= 65_536, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Opens a link outside the app, only right after the user touched the ad.
    private func openExternal(_ url: URL) {
        guard touchedRecently else {
            Log.sdk.warning("ignored a link from the ad page without a user touch")
            return
        }
        lastTouch = -.infinity
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}

extension AdWebView: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        guard navigationAction.targetFrame?.isMainFrame ?? false else {
            // Iframes inside a creative load their own HTTPS content; a link to a new window is
            // opened outside only when the user tapped it.
            if navigationAction.targetFrame == nil {
                if navigationAction.navigationType == .linkActivated, isSafeClickUrl(url) { openExternal(url) }
                decisionHandler(.cancel)
                return
            }
            let scheme = url.scheme?.lowercased()
            decisionHandler(scheme == "https" || scheme == "about" ? .allow : .cancel)
            return
        }
        if isAllowed(url) {
            decisionHandler(.allow)
            return
        }
        if navigationAction.navigationType == .linkActivated, isSafeClickUrl(url) { openExternal(url) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse, http.statusCode >= 400 {
            decisionHandler(.cancel)
            failLoad()
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failLoad()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failLoad()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !destroyed, !loadFailed, let url = webView.url, isAllowed(url) else { return }
        if !pageShown {
            pageShown = true
            if let events { SdkEventsReporter.ad(.adLoaded, context: events, adId: nil) }
            // Not from inside the WebKit callback, like the load error.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.destroyed else { return }
                self.onLoad()
            }
        }
        webView.evaluateJavaScript(
            "(function(){try{if(typeof window.__sdkadsPageFinished==='function')window.__sdkadsPageFinished()}catch(e){}})()",
            completionHandler: nil
        )
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page is gone; a blank ad must not stay on screen.
        if pageShown {
            onClose()
        } else {
            failLoad()
        }
    }
}

extension AdWebView: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // target="_blank" and window.open: never a second web view, a tapped link opens outside.
        if let url = navigationAction.request.url, navigationAction.navigationType == .linkActivated, isSafeClickUrl(url) {
            openExternal(url)
        }
        return nil
    }
}

/// A link an ad may open outside the app: http(s) with a host and no user info.
func isSafeClickUrl(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
    guard url.user == nil, url.password == nil else { return false }
    guard let host = url.host, !host.isEmpty else { return false }
    return true
}

/// Notes every touch on the ad without taking it from the web view.
private final class TouchRecorder: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let onTouch: () -> Void

    init(onTouch: @escaping () -> Void) {
        self.onTouch = onTouch
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// WKUserContentController keeps its handlers alive; this breaks the cycle with AdWebView.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: AdWebView?

    init(_ target: AdWebView) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            target?.receive(message)
        }
    }
}
