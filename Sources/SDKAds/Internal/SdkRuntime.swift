import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// State of an initialized SDK: the config, the install's ids and the verified bootstrap document.
final class SdkRuntime {
    let config: SDKAdsConfig
    let networkTokens = NetworkTokens()
    /// The app's signed SDK config (ТЗ 4.4): the cached copy is applied at once.
    let appConfig: AppConfigStore

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let bootstrap: BootstrapStore
    private var loaded: LoadedConfig?

    /// The fields of the verified config the debug panel shows; never its tokens.
    struct LoadedConfig {
        let appId: String
        let endpointHost: String?
        let issuedAt: Int64
        let expiresAt: Int64
    }

    init(config: SDKAdsConfig, defaults: UserDefaults = .standard) {
        self.config = config
        self.defaults = defaults
        self.bootstrap = BootstrapStore(config: config, defaults: defaults)
        self.appConfig = AppConfigStore(sdkConfig: config, defaults: defaults)
        appConfig.runtime = self
    }

    /// The slot of `requestId` goes to the app's ad network: its token for the network's
    /// impression report, and the handoff for the SDK events of the network's answer.
    func recordNetworkDecision(placement: String, token: String?, requestId: String, format: SlotFormat?) {
        networkTokens.record(placement: placement, token: token)
        SdkEventsReporter.handedToNetwork(placement: placement, requestId: requestId, format: format)
    }

    /// A random id of this install, made once and kept in the app's defaults.
    func deviceId() -> String {
        lock.lock()
        defer { lock.unlock() }
        if let existing = defaults.string(forKey: Keys.device), !existing.isEmpty { return existing }
        let created = UUID().uuidString.lowercased()
        defaults.set(created, forKey: Keys.device)
        return created
    }

    /// The viewer's country the server named last, kept across launches: the chain of networks depends on it.
    func viewerGeo() -> String? {
        ViewerGeo.parse(defaults.string(forKey: Keys.viewerGeo))
    }

    func rememberGeo(_ value: String?) {
        guard let value, value != viewerGeo() else { return }
        defaults.set(value, forKey: Keys.viewerGeo)
    }

    func rememberedUserId() -> String? {
        nonEmpty(defaults.string(forKey: Keys.user))
    }

    func persistUserId(_ value: String?) {
        guard let cleaned = nonEmpty(value) else { return }
        defaults.set(cleaned, forKey: Keys.user)
    }

    /// True if a status with this `fingerprint` reached the server less than `maxAge` ago.
    func statusSentRecently(fingerprint: String, now: Date, maxAge: TimeInterval) -> Bool {
        guard defaults.string(forKey: Keys.statusFingerprint) == fingerprint else { return false }
        let age = now.timeIntervalSince1970 - defaults.double(forKey: Keys.statusSentAt)
        return age >= 0 && age < maxAge
    }

    func rememberStatusSent(fingerprint: String, now: Date) {
        defaults.set(fingerprint, forKey: Keys.statusFingerprint)
        defaults.set(now.timeIntervalSince1970, forKey: Keys.statusSentAt)
    }

    /// Fingerprints of the placements registered for `appVersion`; empty after the app is updated.
    func sentPlacements(appVersion: String) -> Set<String> {
        guard defaults.string(forKey: Keys.placementsVersion) == appVersion else { return [] }
        return Set(defaults.stringArray(forKey: Keys.placementsSent) ?? [])
    }

    func rememberPlacementsSent(appVersion: String, fingerprints: [String]) {
        lock.lock()
        defer { lock.unlock() }
        let sent = sentPlacements(appVersion: appVersion).union(fingerprints)
        defaults.set(appVersion, forKey: Keys.placementsVersion)
        defaults.set(sent.sorted(), forKey: Keys.placementsSent)
    }

    /// The placement's format from the server's last X-Ad-Format, kept across launches: a trigger
    /// point asks Appodeal about the right ad type from its first call in a new session.
    /// The time is kept too: a trigger point that does not ask the server for a format it may not
    /// show asks again once that answer is old (`TriggerSlot.staleAfter`).
    func rememberFormat(placement: String, format: String, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var formats = defaults.dictionary(forKey: Keys.placementFormats) as? [String: String] ?? [:]
        var times = defaults.dictionary(forKey: Keys.placementFormatsAt) as? [String: Double] ?? [:]
        let at = now.timeIntervalSince1970
        // Unchanged and recent: no write to the defaults on every ad answer.
        if formats[placement] == format, let last = times[placement], at - last >= 0, at - last < Self.formatRewriteInterval { return }
        // A bound on what an app with many generated keys can store in the defaults.
        if formats[placement] == nil, formats.count >= Self.maxRememberedFormats {
            formats.removeAll()
            times.removeAll()
        }
        formats[placement] = format
        times[placement] = at
        defaults.set(formats, forKey: Keys.placementFormats)
        defaults.set(times, forKey: Keys.placementFormatsAt)
    }

    /// The remembered format and its age in seconds (nil if the time is unknown).
    func rememberedFormat(placement: String, now: Date = Date()) -> (format: String, age: TimeInterval?)? {
        lock.lock()
        defer { lock.unlock() }
        guard let format = (defaults.dictionary(forKey: Keys.placementFormats) as? [String: String])?[placement] else { return nil }
        let at = (defaults.dictionary(forKey: Keys.placementFormatsAt) as? [String: Double])?[placement]
        return (format, at.map { now.timeIntervalSince1970 - $0 })
    }

    private static let maxRememberedFormats = 200
    private static let formatRewriteInterval: TimeInterval = 600

    /// The verified bootstrap document: from memory, from the defaults, or downloaded from the publisher site.
    func session() async throws -> BootstrapDocument {
        let document = try await bootstrap.session()
        remember(document)
        return document
    }

    private func remember(_ document: BootstrapDocument) {
        let info = LoadedConfig(
            appId: document.appId, endpointHost: URL(string: document.endpoint)?.host?.lowercased(),
            issuedAt: document.issuedAt, expiresAt: document.expiresAt
        )
        lock.lock()
        loaded = info
        lock.unlock()
        appConfig.sessionKnown(pid: document.appId)
    }

    /// The config of the last `session()`, without waiting or downloading anything.
    func loadedConfig() -> LoadedConfig? {
        lock.lock()
        defer { lock.unlock() }
        return loaded
    }

    /// The server refused `token` (401): it was replaced in the admin. The cached config is dropped,
    /// so the next request downloads the current one from the publisher site.
    func tokenRejected(_ token: String) async {
        await bootstrap.forget(rejectedToken: token)
    }

    enum Keys {
        static let device = "online.sdkads.device_id"
        static let user = "online.sdkads.user_id"
        static let viewerGeo = "online.sdkads.viewer_geo"
        static let bootConfigId = "online.sdkads.boot_cfg"
        static let bootRaw = "online.sdkads.boot_raw"
        static let statusFingerprint = "online.sdkads.status_fp"
        static let statusSentAt = "online.sdkads.status_at"
        static let placementsVersion = "online.sdkads.placements_version"
        static let placementsSent = "online.sdkads.placements_sent"
        static let placementFormats = "online.sdkads.placement_formats"
        static let placementFormatsAt = "online.sdkads.placement_formats_at"
    }
}

/// Downloads and verifies the signed config, one download at a time.
///
/// A document is used while it has more than a day left, or until the server refuses its token.
/// The raw signed text is cached, not the fields read from it, so a cached copy is verified again
/// with the pinned key on every launch.
private actor BootstrapStore {
    private static let refreshMargin: Int64 = 86_400
    /// At most one re-download per this interval after refused tokens, so a site that still serves
    /// the old file is not asked on every ad request.
    private static let forgetInterval: TimeInterval = 600

    private let config: SDKAdsConfig
    private let defaults: UserDefaults
    private var cached: BootstrapDocument?
    private var loading: Task<BootstrapDocument, Error>?
    private var lastForget: Date?

    init(config: SDKAdsConfig, defaults: UserDefaults) {
        self.config = config
        self.defaults = defaults
    }

    func session() async throws -> BootstrapDocument {
        if let cached, cached.expiresAt > now() + Self.refreshMargin { return cached }
        if let loading { return try await loading.value }
        let task = Task { try await self.load() }
        loading = task
        defer { loading = nil }
        let document = try await task.value
        cached = document
        return document
    }

    func forget(rejectedToken token: String) {
        let now = Date()
        if let lastForget, now.timeIntervalSince(lastForget) < Self.forgetInterval { return }
        var forgotten = false
        if cached?.accessToken == token {
            cached = nil
            forgotten = true
        }
        if let raw = defaults.string(forKey: SdkRuntime.Keys.bootRaw), (try? verify(raw))?.accessToken == token {
            defaults.removeObject(forKey: SdkRuntime.Keys.bootRaw)
            forgotten = true
        }
        if forgotten {
            lastForget = now
            Log.sdk.warning("delivery token refused; the signed config will be downloaded again")
        }
    }

    private func load() async throws -> BootstrapDocument {
        if let stored = readStored() {
            Self.logLoaded(stored, from: "the app's cache")
            return stored
        }
        let (document, raw) = try await fetchAndVerify()
        defaults.set(config.configId, forKey: SdkRuntime.Keys.bootConfigId)
        defaults.set(raw, forKey: SdkRuntime.Keys.bootRaw)
        Self.logLoaded(document, from: "the publisher site")
        return document
    }

    private static func logLoaded(_ document: BootstrapDocument, from source: String) {
        Log.debug("signed config loaded from \(source): app \(document.appId), endpoint \(DebugMask.hostAndPath(URL(string: document.endpoint))), expires \(Date(timeIntervalSince1970: TimeInterval(document.expiresAt)))")
    }

    private func readStored() -> BootstrapDocument? {
        guard defaults.string(forKey: SdkRuntime.Keys.bootConfigId) == config.configId,
              let raw = defaults.string(forKey: SdkRuntime.Keys.bootRaw),
              let document = try? verify(raw),
              document.expiresAt > now() + Self.refreshMargin else {
            return nil
        }
        return document
    }

    private func fetchAndVerify() async throws -> (BootstrapDocument, String) {
        let site = config.publisherSite
        guard let host = URL(string: site)?.host?.lowercased() else { throw BootstrapError("Invalid publisher site") }
        var lastError: Error = BootstrapError("Bootstrap config not found")
        for path in ["/.well-known/p/\(config.configId).json", "/\(config.configId).json"] {
            guard let url = URL(string: site + path) else { continue }
            do {
                let response = try await Http.get(
                    url,
                    headers: ["Accept": "application/json"],
                    maxBytes: BootstrapVerifier.maxDocumentBytes,
                    allowedHost: host
                )
                guard (200...299).contains(response.code) else {
                    lastError = BootstrapError("Config HTTP \(response.code) at \(path)")
                    continue
                }
                let raw = response.text
                return (try verify(raw), raw)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func verify(_ raw: String) throws -> BootstrapDocument {
        try BootstrapVerifier.verify(
            json: raw,
            pinnedPublicKey: config.publicKey,
            now: now(),
            expectedBundleId: config.bundleId,
            edgeApex: config.edgeApex
        )
    }

    private func now() -> Int64 {
        Int64(Date().timeIntervalSince1970)
    }
}
