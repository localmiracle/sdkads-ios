import CoreGraphics
import Foundation

/// Kinds of the SDK's raw event log (ТЗ 9.1), POST /api/v1/sdk-events.
public enum SdkEventKind: String, CaseIterable {
    case adRequest = "ad_request"
    case sourceAttempt = "source_attempt"
    case adLoaded = "ad_loaded"
    case impression
    case viewableImpression = "viewable_impression"
    case click
    case close
    case reward
    case videoQuartile = "video_quartile"
    case revenue
}

/// How one source of the chain answered a slot.
public enum SourceResult: String {
    case fill
    case noFill = "no_fill"
    case error
    case timeout
}

/// Who served or was asked: our server and creatives, or an ad network of the app.
public enum EventSource: String {
    case sdkads
    case appodeal
    case admob
    case unity
    case applovin

    /// The source's own name, for people.
    public var title: String {
        switch self {
        case .sdkads: return "SDK Ads"
        case .appodeal: return "Appodeal"
        case .admob: return "AdMob"
        case .unity: return "Unity Ads"
        case .applovin: return "AppLovin MAX"
        }
    }
}

/// Fields every event carries, read from the device when the event is made.
public struct EventCommon: Equatable {
    public var appVersion: String?
    public var sdkVersion: String
    public var osVersion: String?
    /// wifi, cellular, ethernet, offline or other.
    public var networkType: String?
    public var userId: String?
    /// granted, denied or unknown (`ConsentInput.eventConsent`).
    public var consent: String?

    public init(appVersion: String?, sdkVersion: String, osVersion: String?, networkType: String?, userId: String?, consent: String?) {
        self.appVersion = appVersion
        self.sdkVersion = sdkVersion
        self.osVersion = osVersion
        self.networkType = networkType
        self.userId = userId
        self.consent = consent
    }
}

/// One event of the log. Only the keys the server accepts are encoded, and a value it would
/// refuse is left out rather than failing the event; `json` is nil when a required value is invalid.
public struct SdkEvent {
    private static let eventIdPattern = Pattern("[A-Za-z0-9-]{8,64}")
    private static let requestIdPattern = Pattern("[A-Za-z0-9_-]{8,64}")
    private static let placementPattern = Pattern("[a-z][a-z0-9_]{1,159}")
    private static let networkNamePattern = Pattern("[A-Za-z0-9][A-Za-z0-9 _.()-]{0,47}")
    private static let adIdPattern = Pattern("[A-Za-z0-9_-]{1,64}")
    private static let currencyPattern = Pattern("[A-Z]{3}")
    private static let precisionPattern = Pattern("[a-z_]{1,32}")
    private static let userIdPattern = Pattern("[A-Za-z0-9_.:-]{1,128}")
    private static let appVersionPattern = Pattern("[0-9A-Za-z][0-9A-Za-z ._+()-]{0,63}")
    private static let osVersionPattern = Pattern("[0-9A-Za-z][0-9A-Za-z ._-]{0,31}")
    private static let sdkVersionPattern = Pattern("[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}(-[A-Za-z0-9.]{1,16})?")
    private static let formats: Set<String> = ["Banner", "MREC", "Native", "Interstitial", "Rewarded", "AppOpen"]
    private static let networkTypes: Set<String> = ["wifi", "cellular", "ethernet", "offline", "other"]
    private static let consents: Set<String> = ["granted", "denied", "unknown"]
    private static let quartiles: Set<Int> = [25, 50, 75, 100]
    public static let maxLatencyMs = 600_000

    public let eventId: String
    public let kind: SdkEventKind
    /// Device clock, milliseconds since 1970.
    public let deviceTs: Int64
    public var requestId: String?
    public var placement: String?
    public var format: String?
    public var source: EventSource?
    public var networkName: String?
    public var adId: String?
    public var result: SourceResult?
    public var latencyMs: Int?
    public var quartile: Int?
    public var revenue: Double?
    public var currency: String?
    public var revenuePrecision: String?

    public init(kind: SdkEventKind, at date: Date, eventId: String = UUID().uuidString.lowercased()) {
        self.kind = kind
        self.eventId = eventId
        self.deviceTs = EventTime.ms(date)
    }

    /// The event object of the request body, with the common fields.
    public func json(common: EventCommon) -> [String: Any]? {
        guard Self.eventIdPattern.matches(eventId), deviceTs > 0 else { return nil }
        var object: [String: Any] = ["event_id": eventId, "event": kind.rawValue, "device_ts": deviceTs]
        func put(_ key: String, _ value: String?, _ valid: (String) -> Bool) {
            if let value, valid(value) { object[key] = value }
        }
        put("request_id", requestId, Self.requestIdPattern.matches)
        put("placement", placement, Self.placementPattern.matches)
        put("format", format, Self.formats.contains)
        object["source"] = source?.rawValue
        put("ad_id", adId, Self.adIdPattern.matches)
        if source == .appodeal { put("network_name", networkName, Self.networkNamePattern.matches) }
        switch kind {
        case .sourceAttempt:
            guard let result else { return nil }
            object["result"] = result.rawValue
            if let latencyMs, (0...Self.maxLatencyMs).contains(latencyMs) { object["latency_ms"] = latencyMs }
        case .videoQuartile:
            guard let quartile, Self.quartiles.contains(quartile) else { return nil }
            object["quartile"] = quartile
        case .revenue:
            guard let revenue, revenue.isFinite, (0...NetworkImpression.maxRevenue).contains(revenue) else { return nil }
            object["revenue"] = revenue
            object["currency"] = currency.flatMap { Self.currencyPattern.matches($0) ? $0 : nil } ?? "USD"
            put("revenue_precision", revenuePrecision, Self.precisionPattern.matches)
        default:
            break
        }
        put("app_version", common.appVersion, Self.appVersionPattern.matches)
        put("sdk_version", common.sdkVersion, Self.sdkVersionPattern.matches)
        object["os"] = "ios"
        put("os_version", common.osVersion, Self.osVersionPattern.matches)
        put("network_type", common.networkType, Self.networkTypes.contains)
        put("user_id", common.userId, Self.userIdPattern.matches)
        put("consent", common.consent, Self.consents.contains)
        return object
    }

    /// The request id of an answer without the server's X-Request-Id: `c_` and 32 hex digits.
    public static func clientRequestId(_ uuid: UUID = UUID()) -> String {
        "c_" + uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// The server's X-Request-Id if it is a valid request id.
    public static func requestId(header: String?) -> String? {
        guard let value = header?.trimmed, requestIdPattern.matches(value) else { return nil }
        return value
    }
}

public enum EventTime {
    public static func ms(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}

public extension ConsentInput {
    /// The consent of an event: granted when the advertising ID may be read, denied after a
    /// refusal under any law, for a child or without LGPD consent, unknown otherwise.
    var eventConsent: String {
        if allowsAdvertisingId() { return "granted" }
        let optedOut = usPrivacy.map { Array($0)[2] == "Y" } ?? false
        if childDirected || lgpd == false || optedOut || (gdprApplies == true && gdprConsent == false) { return "denied" }
        return "unknown"
    }
}

/// The persistent event queue's rules (ТЗ 9.2): at most `maxEvents` (the oldest go), nothing
/// older than `maxAge`, batches of `batchSize` oldest first, and what to do with the server's
/// answer. Holds the encoded events; the platform keeps it on disk.
public struct EventQueue {
    public static let maxEvents = 2000
    public static let maxAge: TimeInterval = 72 * 3600
    public static let batchSize = 100
    /// A batch goes at once when this many are waiting.
    public static let flushCount = 20
    public static let flushInterval: TimeInterval = 30
    private static let backoff: [TimeInterval] = [30, 60, 120, 240, 480, 900]

    public private(set) var events: [[String: Any]] = []
    /// Failed sends in a row; the next attempt waits `retryDelay`.
    public private(set) var failures = 0

    public init(events: [[String: Any]] = []) {
        self.events = events.filter { Self.eventId($0) != nil && Self.deviceTs($0) != nil }
    }

    public var count: Int { events.count }

    /// Local mark of an event recorded in test mode (ТЗ 10.2). It stays in the file, so an event
    /// keeps its mode when it is sent in a later run, and is never sent itself.
    static let testMark = "_sdkads_test"

    /// Adds an encoded event; past `maxEvents` the oldest are dropped. `test`: recorded in test mode.
    public mutating func append(_ event: [String: Any], test: Bool = false) {
        guard Self.eventId(event) != nil, Self.deviceTs(event) != nil else { return }
        var event = event
        if test { event[Self.testMark] = true } else { event.removeValue(forKey: Self.testMark) }
        events.append(event)
        if events.count > Self.maxEvents { events.removeFirst(events.count - Self.maxEvents) }
    }

    /// Drops events older than `maxAge` at `now`; true if anything went.
    @discardableResult
    public mutating func prune(now: Date) -> Bool {
        let oldest = EventTime.ms(now) - Int64(Self.maxAge * 1000)
        let before = events.count
        events.removeAll { (Self.deviceTs($0) ?? 0) < oldest }
        return events.count != before
    }

    /// The oldest events, at most `batchSize`, all of the oldest one's mode: a batch is either
    /// test traffic or not, so a test event is never billed and a real one is never dropped as test.
    public func nextBatch() -> [[String: Any]] {
        guard let first = events.first else { return [] }
        let test = Self.isTest(first)
        return Array(events.lazy.filter { Self.isTest($0) == test }.prefix(Self.batchSize))
    }

    /// The server's answer for a batch: `status` nil means no answer (timeout, network error).
    /// A success removes the batch; 429, 5xx and no answer keep it for a retry after `retryDelay`,
    /// and so does 401: the token was rotated and the retry goes with the new one (the size and
    /// age limits bound a token that stays bad). Any other answer drops it for good. Returns whether the batch was dropped as refused.
    @discardableResult
    public mutating func handle(batch: [[String: Any]], status: Int?) -> Bool {
        let ids = Set(batch.compactMap(Self.eventId))
        switch status {
        case .some(200...299):
            events.removeAll { Self.eventId($0).map(ids.contains) ?? false }
            failures = 0
            return false
        case .none, .some(401), .some(429), .some(500...599):
            failures += 1
            return false
        default:
            events.removeAll { Self.eventId($0).map(ids.contains) ?? false }
            return true
        }
    }

    /// How long to wait before the next send after `failures` failures in a row.
    public var retryDelay: TimeInterval {
        failures == 0 ? 0 : Self.backoff[min(failures, Self.backoff.count) - 1]
    }

    /// The request body: the batch and the device time of this attempt, with "test": true for a
    /// batch of test mode.
    public static func body(batch: [[String: Any]], sentAt: Date) -> [String: Any] {
        let events = batch.map { event -> [String: Any] in
            var event = event
            event.removeValue(forKey: testMark)
            return event
        }
        return TestMode.marked(["sent_at": EventTime.ms(sentAt), "events": events], testMode: batch.contains(where: isTest))
    }

    private static func isTest(_ event: [String: Any]) -> Bool {
        (event[testMark] as? Bool) ?? false
    }

    private static func eventId(_ event: [String: Any]) -> String? {
        event["event_id"] as? String
    }

    private static func deviceTs(_ event: [String: Any]) -> Int64? {
        (event["device_ts"] as? NSNumber)?.int64Value
    }
}

/// Whether an ad view is a viewable impression (MRC): at least half of it on screen for one
/// second without a break, two for a video. Fed by samples; fires once.
public struct ViewabilityMeter {
    public static let minFraction = 0.5
    public static let displayDuration: TimeInterval = 1
    public static let videoDuration: TimeInterval = 2

    private var visibleSince: TimeInterval?
    public private(set) var fired = false

    public init() {}

    /// One sample at monotonic time `now`; true exactly once, when the view has been viewable long enough.
    public mutating func sample(fraction: Double, video: Bool, now: TimeInterval) -> Bool {
        guard !fired else { return false }
        guard fraction >= Self.minFraction else {
            visibleSince = nil
            return false
        }
        let since = visibleSince ?? now
        visibleSince = since
        guard now - since >= (video ? Self.videoDuration : Self.displayDuration) else { return false }
        fired = true
        return true
    }

    /// The share of `rect` (in window coordinates) left after clipping by each of `clips`.
    public static func visibleFraction(of rect: CGRect, clippedBy clips: [CGRect]) -> Double {
        let area = Double(rect.width * rect.height)
        guard area > 0 else { return 0 }
        var visible = rect
        for clip in clips {
            visible = visible.intersection(clip)
            if visible.isNull || visible.isEmpty { return 0 }
        }
        return min(1, Double(visible.width * visible.height) / area)
    }
}

/// Slots handed to the app's ad network, per placement: the request they came from and when, so
/// the network's later no-fill or impression is logged as that request's Appodeal attempt.
public final class NetworkHandoffs {
    public struct Handoff: Equatable {
        public let requestId: String
        public let format: String?
        public let at: Date
    }

    /// A handoff older than this is not the one the network answers for.
    public static let maxAge: TimeInterval = 3600
    private static let maxPlacements = 200

    private let lock = NSLock()
    private var handoffs: [String: Handoff] = [:]

    public init() {}

    public func record(placement: String, requestId: String, format: String?, at: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        if handoffs[placement] == nil, handoffs.count >= Self.maxPlacements { handoffs.removeAll() }
        handoffs[placement] = Handoff(requestId: requestId, format: format, at: at)
    }

    /// The handoff of `placement`, removed: the network answers once per handoff.
    public func take(placement: String, now: Date = Date()) -> Handoff? {
        lock.lock()
        defer { lock.unlock() }
        guard let handoff = handoffs.removeValue(forKey: placement) else { return nil }
        let age = now.timeIntervalSince(handoff.at)
        return age >= 0 && age < Self.maxAge ? handoff : nil
    }

    /// Milliseconds from the handoff to `now`, within what an event accepts.
    public static func latencyMs(_ handoff: Handoff, now: Date) -> Int? {
        let ms = Int((now.timeIntervalSince(handoff.at) * 1000).rounded())
        return (0...SdkEvent.maxLatencyMs).contains(ms) ? ms : nil
    }
}
