import Foundation

/// One placement in the app's signed SDK config (ТЗ 4.4).
public struct PlacementConfig: Equatable {
    /// Server spelling: Banner, MREC, Native, Interstitial, Rewarded or AppOpen.
    public let format: String
    public let on: Bool
    /// Banner refresh in seconds, within `DeliveryDecision.refreshRange`.
    public let refresh: Int?
    /// The "every N-th trigger" rule, 2...1000.
    public let everyN: Int?
    /// Feed positions, within `FeedLayout.range`.
    public let feedFirst: Int?
    public let feedStep: Int?
    /// The ad networks asked one after another; nil: the slot goes to Appodeal as a whole.
    public let chain: NetworkChain?
    /// Who the placement is on for; nil: everybody.
    public let audience: AudienceRule?

    public init(format: String, on: Bool, refresh: Int? = nil, everyN: Int? = nil, feedFirst: Int? = nil, feedStep: Int? = nil,
                chain: NetworkChain? = nil, audience: AudienceRule? = nil) {
        self.format = format
        self.on = on
        self.refresh = refresh
        self.everyN = everyN
        self.feedFirst = feedFirst
        self.feedStep = feedStep
        self.chain = chain
        self.audience = audience
    }

    /// The feed layout to use when the feed request fails, if this placement has one.
    public var offlineFeedLayout: FeedLayout? {
        let embedded = [CodePlacement.bannerFormat, CodePlacement.mrecFormat, CodePlacement.nativeFormat]
        guard on, let feedFirst, let feedStep, embedded.contains(format) else { return nil }
        return FeedLayout(first: feedFirst, step: feedStep, format: format)
    }
}

/// The app's SDK config (ТЗ 4.4, 4.3): published in the admin, or the draft on a test device.
public struct AppConfig: Equatable {
    public static let defaultTtl = 900
    public static let ttlRange = 60...86_400

    public let pid: String
    public let version: Int
    public let draft: Bool
    /// The global kill switch: no ads at all, from any source.
    public let kill: Bool
    /// How long the config is fresh, seconds.
    public let ttl: Int
    /// Whether the app's ad network (Appodeal) may take slots.
    public let network: Bool
    /// Subscribers get no ads.
    public let adFreePremium: Bool
    public let placements: [String: PlacementConfig]
    /// When a chain passes a failing network over; nil: never.
    public let breaker: BreakerRule?

    public init(pid: String, version: Int, draft: Bool = false, kill: Bool = false, ttl: Int = defaultTtl, network: Bool = true,
                adFreePremium: Bool = true, placements: [String: PlacementConfig] = [:], breaker: BreakerRule? = nil) {
        self.pid = pid
        self.version = version
        self.draft = draft
        self.kill = kill
        self.ttl = Self.clampTtl(ttl)
        self.network = network
        self.adFreePremium = adFreePremium
        self.placements = placements
        self.breaker = breaker
    }

    public static func clampTtl(_ value: Int?) -> Int {
        guard let value else { return defaultTtl }
        return min(max(value, ttlRange.lowerBound), ttlRange.upperBound)
    }

    /// Whether the config is older than its ttl at `now`; a config without a fetch time is old.
    public func isStale(fetchedAt: Date?, now: Date) -> Bool {
        guard let fetchedAt else { return true }
        let age = now.timeIntervalSince(fetchedAt)
        return age < 0 || age >= TimeInterval(ttl)
    }
}

/// Checks the signed config envelope of GET /api/v1/config (and of the bundled sdkads-config.json):
/// the Ed25519 signature over "sdkads-config-v1\n" + the raw payload bytes with the key pinned in
/// the app, then the payload. The payload is read only after the signature holds.
public enum AppConfigVerifier {
    public static let maxEnvelopeBytes = 262_144
    public static let maxPlacements = 1_000
    static let domain = Data("sdkads-config-v1\n".utf8)

    private static let placementKey = Pattern("[a-z][a-z0-9_]{1,159}")
    private static let formats: Set<String> = [
        CodePlacement.bannerFormat, CodePlacement.mrecFormat, CodePlacement.nativeFormat,
        CodePlacement.interstitialFormat, CodePlacement.rewardedFormat, CodePlacement.appOpenFormat,
    ]

    /// `expectedPid`: the app id of the bootstrap session once it is known; nil skips that check
    /// (the caller checks it later). Throws `BootstrapError` with the reason.
    public static func verify(envelope: Data, publicKey: String, expectedPid: String?) throws -> AppConfig {
        guard envelope.count <= maxEnvelopeBytes else { throw BootstrapError("Config document is too large") }
        guard let object = (try? JSONSerialization.jsonObject(with: envelope)) as? [String: Any] else {
            throw BootstrapError("Malformed config document")
        }
        guard object["alg"] as? String == "Ed25519" else { throw BootstrapError("Unsupported config algorithm") }
        guard let cfg = object["cfg"] as? String, let raw = Base64Url.decode(cfg) else { throw BootstrapError("Missing config payload") }
        guard let signatureText = object["sig"] as? String, let signature = Base64Url.decode(signatureText) else {
            throw BootstrapError("Missing config signature")
        }
        guard let key = Base64Url.decode(publicKey.trimmed) else { throw BootstrapError("Invalid pinned public key") }
        guard Ed25519.verify(publicKey: key, message: domain + raw, signature: signature) else {
            throw BootstrapError("Invalid config signature")
        }
        let config = try payload(raw)
        if let expectedPid, config.pid != expectedPid { throw BootstrapError("Config of another app") }
        return config
    }

    private static func payload(_ raw: Data) throws -> AppConfig {
        guard let fields = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            throw BootstrapError("Malformed config payload")
        }
        guard fields["typ"] as? String == "config" else { throw BootstrapError("Not a config payload") }
        guard integer(fields["v"]) == 1 else { throw BootstrapError("Unsupported config version") }
        guard let pid = (fields["pid"] as? String)?.trimmed, !pid.isEmpty else { throw BootstrapError("Config without an app id") }
        guard let version = integer(fields["version"]) else { throw BootstrapError("Config without a version") }
        var placements: [String: PlacementConfig] = [:]
        if let raw = fields["placements"] {
            guard let entries = raw as? [String: Any] else { throw BootstrapError("Malformed config placements") }
            // Entries the SDK cannot read are left out: the server decides for them as before.
            for (key, value) in entries.prefix(maxPlacements) {
                guard placementKey.matches(key), let placement = placement(value) else { continue }
                placements[key] = placement
            }
        }
        return AppConfig(
            pid: pid,
            version: version,
            draft: try flag(fields["draft"], "draft", default: false),
            kill: try flag(fields["kill"], "kill", default: false),
            ttl: clampedTtl(fields["ttl"]),
            network: try flag(fields["network"], "network", default: false),
            adFreePremium: try flag(fields["adFreePremium"], "adFreePremium", default: true),
            placements: placements,
            breaker: breaker(fields["breaker"])
        )
    }

    /// As on the server: a day.
    private static let maxPauseSeconds = 86_400

    /// Nil also for numbers that would pause a network after its first error, or not at all.
    private static func breaker(_ value: Any?) -> BreakerRule? {
        guard let fields = value as? [String: Any], let errors = integer(fields["errors"]), let seconds = integer(fields["pause"]),
              errors >= 2, seconds > 0 else { return nil }
        return BreakerRule(errors: errors, pauseMs: min(seconds, maxPauseSeconds) * 1000)
    }

    private static func placement(_ value: Any) -> PlacementConfig? {
        guard let fields = value as? [String: Any], let format = fields["format"] as? String, formats.contains(format),
              let on = boolean(fields["on"]) else { return nil }
        var networks: NetworkChain?
        if let raw = fields["chain"], !(raw is NSNull) {
            // Unreadable is not the same as absent, which means Appodeal alone.
            networks = chain(raw) ?? NetworkChain.none
        }
        var audience: AudienceRule?
        if let raw = fields["aud"], !(raw is NSNull) {
            // The rest of the config still counts; a rule that cannot be read lets nobody in.
            audience = self.audience(raw) ?? AudienceRule.nobody
        }
        func ranged(_ key: String, _ range: ClosedRange<Int>) -> Int? {
            integer(fields[key]).flatMap { range.contains($0) ? $0 : nil }
        }
        return PlacementConfig(
            format: format,
            on: on,
            refresh: ranged("refresh", DeliveryDecision.refreshRange),
            everyN: ranged("everyN", 2...1000),
            feedFirst: ranged("feedFirst", FeedLayout.range),
            feedStep: ranged("feedStep", FeedLayout.range),
            chain: networks,
            audience: audience
        )
    }

    private static func audience(_ value: Any) -> AudienceRule? {
        guard let fields = value as? [String: Any], let id = fields["id"] as? String else { return nil }
        // A field that is there but not of its kind makes the whole rule unreadable.
        func text(_ key: String) -> String?? {
            guard let raw = fields[key], !(raw is NSNull) else { return .some(nil) }
            return (raw as? String).map { .some($0) }
        }
        guard let mode = text("mode"), let low = text("min"), let high = text("max"), let countries = list(fields["geos"]) as? [String] else { return nil }
        var geoMode: AudienceRule.GeoMode?
        if let mode {
            guard let known = AudienceRule.GeoMode(rawValue: mode) else { return nil }
            geoMode = known
        }
        var percent: Int?
        if let raw = fields["pct"], !(raw is NSNull) {
            guard let share = integer(raw), (0...100).contains(share) else { return nil }
            percent = share
        }
        return AudienceRule(placementId: id, geoMode: geoMode, geos: Set(countries), minVersion: low, maxVersion: high, percent: percent)
    }

    private static func chain(_ value: Any) -> NetworkChain? {
        guard let fields = value as? [String: Any], let own = steps(fields["steps"]), let groups = list(fields["geo"]) else { return nil }
        var geo: [NetworkChain.GeoSteps] = []
        for group in groups {
            guard let group = group as? [String: Any], let countries = list(group["geos"]) as? [String], let steps = steps(group["steps"]) else { return nil }
            geo.append(NetworkChain.GeoSteps(geos: Set(countries), steps: steps))
        }
        return NetworkChain(steps: own, geo: geo)
    }

    private static func steps(_ value: Any?) -> [ChainStep]? {
        guard let items = list(value) else { return nil }
        var steps: [ChainStep] = []
        for item in items {
            guard let fields = item as? [String: Any], let source = fields["src"] as? String else { return nil }
            steps.append(ChainStep(
                source: source,
                unit: fields["unit"] as? String,
                floorEcpm: boolean(fields["floor"]) == nil ? (fields["floor"] as? NSNumber)?.doubleValue : nil,
                timeoutMs: integer(fields["ms"]) ?? ChainStep.defaultTimeoutMs
            ))
        }
        return steps
    }

    /// A missing list is empty; nil for a value of another type.
    private static func list(_ value: Any?) -> [Any]? {
        guard let value, !(value is NSNull) else { return [] }
        return value as? [Any]
    }

    private static func clampedTtl(_ value: Any?) -> Int {
        AppConfig.clampTtl(integer(value))
    }

    /// A missing flag takes its default; a flag of another type makes the document malformed.
    private static func flag(_ value: Any?, _ name: String, default fallback: Bool) throws -> Bool {
        guard let value, !(value is NSNull) else { return fallback }
        guard let flag = boolean(value) else { throw BootstrapError("Config field \(name) is not a boolean") }
        return flag
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.rounded() == double, abs(double) < 1e12 else { return nil }
        return Int(double)
    }
}

/// What the config says about one slot (ТЗ 4.3, 4.4, 11.3).
public enum ConfigRules {
    public enum Gate: Equatable {
        /// Ask the server as before.
        case ask
        /// The kill switch is on: nothing, no request.
        case killed
        /// The placement is off in the config: nothing, no request.
        case placementOff
    }

    public static func gate(_ config: AppConfig?, placement: String) -> Gate {
        guard let config else { return .ask }
        if config.kill { return .killed }
        if config.placements[placement]?.on == false { return .placementOff }
        return .ask
    }

    /// The format a slot in a screen layout shows (ТЗ 4.3: the admin changes the format within what
    /// the slot allows, without a release): the one the config has for `placement` when it is one
    /// of `allowed`, otherwise `inCode`, the format the app's code gave the slot.
    public static func slotFormat(_ config: AppConfig?, placement: String, inCode: String, allowed: Set<String>) -> String {
        guard let configured = config?.placements[placement]?.format, allowed.contains(configured) else { return inCode }
        return configured
    }

    /// The placements whose ad the SDK gets ready by itself (ТЗ 5.2: by the moment of the trigger
    /// the ad is loaded): the ones the config has switched on with a format from `fullscreen`.
    public static func preloadable(_ config: AppConfig?, fullscreen: Set<String>) -> [String] {
        guard let config, !config.kill else { return [] }
        return config.placements.filter { $0.value.on && fullscreen.contains($0.value.format) }.keys.sorted()
    }

    /// Whether a slot may go to the networks without the server's decision (the server is
    /// unreachable or gave no usable answer): only by a config that lets Appodeal take slots or has a
    /// chain of networks for the placement. Without a config the slot stays empty. The caller adds
    /// its own conditions (a network can take it, every N-th).
    public static func offlineNetworkAllowed(_ config: AppConfig?, placement: String, premium: Bool) -> Bool {
        guard let config, !config.kill, let slot = config.placements[placement], slot.on else { return false }
        // With Appodeal switched off the server leaves only the other networks in the chains.
        guard config.network || slot.chain?.asksAnyone == true else { return false }
        return !(premium && config.adFreePremium)
    }

    /// The same for one viewer: the placement's rule on countries, app versions and the share of
    /// the audience counts too (ТЗ 4.3, 11.3), so a placement switched on for Brazil only does not
    /// hand its slot to a network elsewhere while our server is away. `geo` is the country the
    /// server told last or the app passed, `userId` the viewer's ID from our server.
    public static func offlineNetworkAllowed(_ config: AppConfig?, placement: String, premium: Bool, geo: String?, appVersion: String?, userId: String?) -> Bool {
        offlineNetworkAllowed(config, placement: placement, premium: premium)
            && audienceAllows(config, placement: placement, geo: geo, appVersion: appVersion, userId: userId)
    }

    /// Whether the placement's rule on countries, versions and the share lets this viewer in; true without a rule.
    public static func audienceAllows(_ config: AppConfig?, placement: String, geo: String?, appVersion: String?, userId: String?) -> Bool {
        config?.placements[placement]?.audience?.allows(geo: geo, appVersion: appVersion, userId: userId) ?? true
    }
}
