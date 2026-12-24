import Foundation
import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// The app's signed SDK config (ТЗ 4.4, 4.3, 11.3): the kill switch, which placements are on,
/// and what the SDK may do while the server is away. Applied from the cache at once, then
/// refreshed from GET /api/v1/config: after its ttl when a slot asks for an ad, when the app
/// comes back from the background, and at initialization. One fetch at a time; the slot never
/// waits for it. Without a cached config the app's bundled sdkads-config.json is used if the app
/// opted in. Every document is verified with the pinned key before it is used, also from storage.
///
/// Sendable by confinement: the state is only touched under `lock`.
final class AppConfigStore: @unchecked Sendable {
    enum Source: Equatable {
        case server
        case cache
        case bundle
    }

    struct Snapshot {
        let config: AppConfig?
        let source: Source?
        let fetchedAt: Date?
    }

    static let bundledFileName = "sdkads-config"
    private static let timeout: TimeInterval = 10
    /// Least time between two fetches: a failed one is not repeated on every slot, and the app
    /// coming back from the background soon after a fetch does not fetch again.
    private static let minInterval: TimeInterval = 30
    private static let maxEtagLength = 200

    private enum Keys {
        static let owner = "online.sdkads.config_owner"
        static let document = "online.sdkads.config_doc"
        static let etag = "online.sdkads.config_etag"
        static let fetchedAt = "online.sdkads.config_at"
    }

    weak var runtime: SdkRuntime?

    private let sdkConfig: SDKAdsConfig
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var config: AppConfig?
    private var source: Source?
    private var etag: String?
    private var fetchedAt: Date?
    private var sessionPid: String?
    private var fetching = false
    private var lastAttempt: Date?
    private var observer: NSObjectProtocol?

    init(sdkConfig: SDKAdsConfig, defaults: UserDefaults) {
        self.sdkConfig = sdkConfig
        self.defaults = defaults
        loadStored()
    }

    func current() -> AppConfig? {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(config: config, source: source, fetchedAt: fetchedAt)
    }

    /// The app id of the verified bootstrap session: a cached or bundled config of another app is dropped.
    func sessionKnown(pid: String) {
        lock.lock()
        sessionPid = pid
        let mismatch = config.map { $0.pid != pid } ?? false
        let dropped = mismatch ? source : nil
        if mismatch {
            config = nil
            source = nil
            etag = nil
            fetchedAt = nil
        }
        lock.unlock()
        guard let dropped else { return }
        if dropped != .bundle { clearStorage() }
        Log.sdk.warning("SDK config dropped: it was made for another app")
    }

    /// A slot asks for an ad: refresh in the background if the config is older than its ttl.
    func refreshIfStale() {
        lock.lock()
        let stale = config.map { $0.isStale(fetchedAt: fetchedAt, now: Date()) } ?? true
        lock.unlock()
        if stale { refresh(reason: "ttl") }
    }

    /// Follows the app back from the background; called once at initialization, on the main thread.
    @MainActor
    func start() {
        guard observer == nil else { return }
        if let cached = current() { preloadFullscreen(cached) }
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh(reason: "foreground")
        }
    }

    /// Fetches the config in the background unless a fetch runs or one started less than 30 s ago.
    func refresh(reason: String) {
        let now = Date()
        lock.lock()
        if fetching || lastAttempt.map({ now.timeIntervalSince($0) < Self.minInterval && now >= $0 }) == true {
            lock.unlock()
            return
        }
        fetching = true
        lastAttempt = now
        lock.unlock()
        Log.debug("SDK config refresh (\(reason))")
        Task.detached(priority: .utility) { [weak self] in
            await self?.fetch()
            self?.finishFetch()
        }
    }

    private func finishFetch() {
        lock.lock()
        fetching = false
        lock.unlock()
    }

    // MARK: Fetch

    private func fetch() async {
        guard let runtime else { return }
        do {
            let session = try await runtime.session()
            let deviceId = runtime.deviceId()
            let query: [(String, String)] = [("app_id", session.appId), ("device_id", deviceId)]
            guard let host = URL(string: session.endpoint)?.host?.lowercased(),
                  let url = URL(string: session.endpoint + "/api/v1/config?" + QueryString.encode(query)) else { return }
            var headers = ["Accept": "application/json", "X-Device-Id": deviceId]
            if let etag = currentEtag() { headers["If-None-Match"] = etag }
            let response = try await SignedRequest.send(session: session, method: "GET", url: url, query: query, headers: headers) { headers in
                try await Http.get(url, headers: headers, maxBytes: AppConfigVerifier.maxEnvelopeBytes, allowedHost: host, timeout: Self.timeout, followRedirects: false)
            }
            switch response.code {
            case 200:
                accept(response.body, etag: response.header("ETag"), pid: session.appId)
            case 304:
                notModified()
            default:
                if SignedRequest.tokenRefused(response) { await runtime.tokenRejected(session.accessToken) }
                Log.sdk.info("SDK config not refreshed: HTTP \(response.code); the current one stays")
            }
        } catch {
            Log.sdk.info("SDK config not refreshed (\(String(describing: type(of: error)), privacy: .public)); the current one stays")
        }
    }

    private func currentEtag() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return source == .bundle ? nil : etag
    }

    private func accept(_ body: Data, etag rawEtag: String?, pid: String) {
        let config: AppConfig
        do {
            config = try AppConfigVerifier.verify(envelope: body, publicKey: sdkConfig.publicKey, expectedPid: pid)
        } catch {
            Log.sdk.warning("SDK config refused: \(String(describing: error), privacy: .public); the current one stays")
            return
        }
        let etag = Self.cleanEtag(rawEtag)
        let now = Date()
        lock.lock()
        self.config = config
        source = .server
        self.etag = etag
        fetchedAt = now
        lock.unlock()
        defaults.set(sdkConfig.configId, forKey: Keys.owner)
        defaults.set(String(decoding: body, as: UTF8.self), forKey: Keys.document)
        if let etag { defaults.set(etag, forKey: Keys.etag) } else { defaults.removeObject(forKey: Keys.etag) }
        defaults.set(now.timeIntervalSince1970, forKey: Keys.fetchedAt)
        noteKnown(config)
        preloadFullscreen(config)
        Log.debug("SDK config 200: version \(config.version)\(config.draft ? " (draft)" : ""), kill \(config.kill), network \(config.network), ttl \(config.ttl) s, \(config.placements.count) placements; applied")
    }

    private func notModified() {
        let now = Date()
        lock.lock()
        let fromServer = config != nil && source != .bundle
        if fromServer { fetchedAt = now }
        let version = config?.version
        lock.unlock()
        guard fromServer else { return }
        defaults.set(now.timeIntervalSince1970, forKey: Keys.fetchedAt)
        Log.debug("SDK config 304: version \(version ?? 0) is current")
    }

    // MARK: Storage

    private func loadStored() {
        if defaults.string(forKey: Keys.owner) == sdkConfig.configId, let text = defaults.string(forKey: Keys.document) {
            do {
                let stored = try AppConfigVerifier.verify(envelope: Data(text.utf8), publicKey: sdkConfig.publicKey, expectedPid: nil)
                let at = defaults.object(forKey: Keys.fetchedAt) as? Double
                config = stored
                source = .cache
                etag = Self.cleanEtag(defaults.string(forKey: Keys.etag))
                fetchedAt = at.map(Date.init(timeIntervalSince1970:))
                noteKnown(stored)
                Log.debug("SDK config applied from the cache: version \(stored.version)\(stored.draft ? " (draft)" : ""), kill \(stored.kill)")
                return
            } catch {
                Log.sdk.warning("cached SDK config refused (\(String(describing: error), privacy: .public)); dropped")
                clearStorage()
            }
        } else if defaults.string(forKey: Keys.document) != nil {
            clearStorage()
        }
        guard sdkConfig.useBundledConfig else { return }
        guard let url = Bundle.main.url(forResource: Self.bundledFileName, withExtension: "json") else {
            Log.sdk.warning("useBundledConfig is on but sdkads-config.json is not in the app bundle")
            return
        }
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let bundled = try AppConfigVerifier.verify(envelope: data, publicKey: sdkConfig.publicKey, expectedPid: nil)
            config = bundled
            source = .bundle
            noteKnown(bundled)
            Log.debug("SDK config applied from the app bundle: version \(bundled.version)")
        } catch {
            Log.sdk.warning("bundled sdkads-config.json refused: \(String(describing: error), privacy: .public)")
        }
    }

    private func clearStorage() {
        [Keys.owner, Keys.document, Keys.etag, Keys.fetchedAt].forEach(defaults.removeObject(forKey:))
    }

    private static let fullscreenFormats: Set<String> = [CodePlacement.interstitialFormat, CodePlacement.rewardedFormat, CodePlacement.appOpenFormat]

    /// ТЗ 5.2: the ad of every full-screen placement the config has switched on is got ready as
    /// soon as the config is known, so a trigger finds it loaded without the app asking for it.
    /// The preloader does one placement at most once a minute, so a config fetched again costs
    /// nothing.
    private func preloadFullscreen(_ config: AppConfig) {
        let placements = ConfigRules.preloadable(config, fullscreen: Self.fullscreenFormats)
        guard !placements.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let runtime = self?.runtime else { return }
            for key in placements {
                guard let format = SlotFormat.allCases.first(where: { $0.serverName == config.placements[key]?.format }) else { continue }
                CreativePreloader.preload(runtime: runtime, placement: key, format: format)
            }
        }
    }

    /// The config's placements for the debug panel.
    private func noteKnown(_ config: AppConfig) {
        for (key, placement) in config.placements { DebugState.placements.known(key, format: placement.format) }
    }

    /// An ETag the SDK can send back as is: printable ASCII and short.
    private static func cleanEtag(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespaces), !value.isEmpty, value.count <= maxEtagLength,
              value.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7e }) else { return nil }
        return value
    }
}
