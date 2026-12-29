import Foundation

/// Test mode (ТЗ 10.2): real ads and rules, but the server marks the traffic `test`, never bills
/// it and keeps it out of campaign limits. The markers are sent only when test mode is on.
public enum TestMode {
    public static let queryParameter = (name: "test", value: "1")
    public static let bodyKey = "test"

    /// `fields` with "test": true in test mode, unchanged otherwise (never "test": false).
    public static func marked(_ fields: [String: Any], testMode: Bool) -> [String: Any] {
        guard testMode else { return fields }
        var result = fields
        result[bodyKey] = true
        return result
    }

    /// The `testMode` value of sdkads.json: only a JSON boolean counts, so "true" or 1 is not taken
    /// for a switch the developer did not mean to set. Nil when it is not a boolean.
    public static func configFlag(_ raw: Any?) -> Bool? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

/// What the logs and the debug panel may show of values that are secret or carry tokens.
public enum DebugMask {
    /// The last 4 characters behind a fixed mask, so neither the key nor its length shows;
    /// a value of 4 characters or fewer is hidden whole.
    public static func secret(_ value: String?) -> String {
        guard let text = value?.trimmed, !text.isEmpty else { return "—" }
        return text.count > 4 ? "••••" + text.suffix(4) : "••••"
    }

    /// Host and path of `url`: its query and fragment may carry tokens and ids.
    public static func hostAndPath(_ url: URL?) -> String {
        guard let url, let host = url.host else { return "—" }
        return host.lowercased() + url.path
    }

    private static let headerPattern = Pattern("[A-Za-z0-9_.:-]{1,64}")

    /// A short server header value (decision, no-fill reason) if it looks like one; nil otherwise.
    public static func headerValue(_ raw: String?) -> String? {
        guard let value = raw?.trimmed, headerPattern.matches(value) else { return nil }
        return value
    }
}

/// One SDK event as the debug panel lists it.
public struct DebugEvent: Equatable {
    public let at: Date
    public let kind: String
    public let placement: String?
    public let source: String?
    public let result: String?

    public init(at: Date, kind: String, placement: String?, source: String?, result: String?) {
        self.at = at
        self.kind = kind
        self.placement = placement
        self.source = source
        self.result = result
    }
}

/// The latest SDK events of this run, the newest `capacity` of them. Thread-safe.
public final class RecentEvents {
    private let capacity: Int
    private let lock = NSLock()
    private var ring: [DebugEvent] = []
    private var next = 0

    public init(capacity: Int = 50) {
        self.capacity = max(1, capacity)
    }

    public func record(_ event: DebugEvent) {
        lock.lock()
        defer { lock.unlock() }
        if ring.count < capacity {
            ring.append(event)
        } else {
            ring[next] = event
        }
        next = (next + 1) % capacity
    }

    /// Newest first.
    public func snapshot() -> [DebugEvent] {
        lock.lock()
        defer { lock.unlock() }
        guard ring.count == capacity else { return ring.reversed() }
        return Array((ring[next...] + ring[..<next]).reversed())
    }
}

/// One source asked for a slot and what it answered (the source_attempt of ТЗ 9.1).
public struct DebugAttempt: Equatable {
    public let source: String
    public let result: String
    public let latencyMs: Int?

    public init(source: String, result: String, latencyMs: Int?) {
        self.source = source
        self.result = result
        self.latencyMs = latencyMs
    }
}

/// The last ad request of a placement. `decision` is house, network or none; `fromServer` is false
/// when the SDK decided without the server's answer.
public struct DebugRequest: Equatable {
    public let at: Date
    public let requestId: String
    public internal(set) var decision: String
    public let fromServer: Bool
    public let noFillReason: String?
    public internal(set) var attempts: [DebugAttempt]

    public init(at: Date, requestId: String, decision: String, fromServer: Bool, noFillReason: String?, attempts: [DebugAttempt]) {
        self.at = at
        self.requestId = requestId
        self.decision = decision
        self.fromServer = fromServer
        self.noFillReason = noFillReason
        self.attempts = attempts
    }
}

/// How the SDK runs a placement's slot: which sources, in which order. The decision of the last
/// request is shown apart from it.
public enum DebugChain: Equatable {
    /// SDK Ads first, then the app's network (banners, interstitials, rewarded, triggers).
    case withNetwork
    /// An ad row of a feed: SDK Ads only.
    case feed
    /// App open: Appodeal has none, SDK Ads only.
    case appOpen
    /// The network had no ad for a slot it was given; SDK Ads is asked after it.
    case afterNetwork

    /// `premium`: the user is a subscriber, who gets no ads from either source.
    public func text(appodealPresent: Bool, premium: Bool) -> String {
        if premium { return "без рекламы (подписчик)" }
        switch self {
        case .withNetwork: return appodealPresent ? "SDK Ads → Appodeal" : "только SDK Ads (Appodeal нет в приложении)"
        case .feed: return "только SDK Ads (лента)"
        case .appOpen: return "только SDK Ads (app open, у Appodeal его нет)"
        case .afterNetwork: return "Appodeal → SDK Ads (после no-fill сети)"
        }
    }

    /// The order of a placement whose admin chain has `steps` for the viewer's country.
    public static func text(steps: [ChainStep], appodealPresent: Bool, premium: Bool, adapters: [String] = []) -> String {
        if premium { return "без рекламы (подписчик)" }
        if steps.isEmpty { return "только SDK Ads (сетей в цепочке нет)" }
        let networks = steps.map { step -> String in
            var notes: [String] = []
            let present = step.source == EventSource.appodeal.rawValue ? appodealPresent : adapters.contains(step.source)
            if !present { notes.append("нет в приложении") }
            if let floor = step.floorEcpm { notes.append("от $\(NSNumber(value: floor).stringValue)") }
            notes.append("\(NSNumber(value: Double(step.timeoutMs) / 1000).stringValue) с")
            return "\(EventSource(rawValue: step.source)?.title ?? step.source) (\(notes.joined(separator: ", ")))"
        }
        return (["SDK Ads"] + networks).joined(separator: " → ")
    }
}

/// A placement as the debug panel shows it.
public struct DebugPlacement: Equatable {
    public let key: String
    public var format: String?
    public var chain: DebugChain?
    public var lastRequest: DebugRequest?

    public init(key: String, format: String?, chain: DebugChain?, lastRequest: DebugRequest?) {
        self.key = key
        self.format = format
        self.chain = chain
        self.lastRequest = lastRequest
    }
}

/// Placements of this run, registered or asked for, with their last request. Thread-safe and
/// bounded: an app with generated keys cannot grow it without end.
public final class PlacementTraces {
    public static let maxPlacements = 200
    /// SDK Ads, the longest chain and SDK Ads again after it.
    public static let maxAttempts = 12
    public static let maxKeyLength = 160

    private let lock = NSLock()
    private var placements: [String: DebugPlacement] = [:]

    public init() {}

    /// A placement the app declared or uses; an earlier format or request is kept.
    public func known(_ key: String, format: String?) {
        update(key) { placement in
            if placement.format == nil { placement.format = format }
        }
    }

    /// The answer for `key`: it becomes the placement's last request. With `continues` the slot was
    /// asked for again because no network had an ad for it: the attempts before stay in the list.
    public func request(_ key: String, format: String, chain: DebugChain, request: DebugRequest, continues: Bool = false) {
        update(key) { placement in
            placement.format = format
            placement.chain = chain
            var request = request
            let before = continues && placement.lastRequest?.decision == "network" ? placement.lastRequest?.attempts ?? [] : []
            request.attempts = Array((before + request.attempts).prefix(Self.maxAttempts))
            placement.lastRequest = request
        }
    }

    /// A later source attempt of the request `requestId` (the network's no-fill or fill); ignored
    /// when the placement has asked again since.
    public func attempt(_ key: String, requestId: String, attempt: DebugAttempt) {
        lock.lock()
        defer { lock.unlock() }
        guard var placement = placements[Self.cut(key)], var request = placement.lastRequest,
              request.requestId == requestId, request.attempts.count < Self.maxAttempts else { return }
        request.attempts.append(attempt)
        placement.lastRequest = request
        placements[placement.key] = placement
    }

    /// What the slot of `requestId` got in the end, when it is not what the server decided.
    public func decided(_ key: String, requestId: String, decision: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var placement = placements[Self.cut(key)], var request = placement.lastRequest, request.requestId == requestId else { return }
        request.decision = decision
        placement.lastRequest = request
        placements[placement.key] = placement
    }

    /// By key.
    public func snapshot() -> [DebugPlacement] {
        lock.lock()
        defer { lock.unlock() }
        return placements.values.sorted { $0.key < $1.key }
    }

    private func update(_ rawKey: String, _ change: (inout DebugPlacement) -> Void) {
        let key = Self.cut(rawKey)
        guard !key.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if placements[key] == nil, placements.count >= Self.maxPlacements { return }
        var placement = placements[key] ?? DebugPlacement(key: key, format: nil, chain: nil, lastRequest: nil)
        change(&placement)
        placements[key] = placement
    }

    private static func cut(_ key: String) -> String {
        String(key.trimmed.prefix(maxKeyLength))
    }
}

/// The SDK's state for the debug panel, read by the SDK without any network call. Never holds
/// the access token, a signature, the advertising id or the full Appodeal key.
public struct DebugConfig: Equatable {
    /// What SDKAds.initialize and the start that follows it took on the main thread, in ms (`StartupBudget`).
    public var startupMs: Int?
    public var sdkVersion: String
    public var platform: String
    public var initialized: Bool
    public var appId: String?
    public var endpointHost: String?
    public var bundleId: String?
    public var issuedAt: Int64?
    public var expiresAt: Int64?
    public var testMode: Bool
    public var verboseLogs: Bool
    public var premium: Bool
    public var gdprPresent: Bool
    public var ccpaPresent: Bool
    public var coppa: Bool
    public var tcfPresent: Bool
    public var advertisingIdAllowed: Bool
    public var appodealPresent: Bool
    public var appodealInitialized: Bool
    public var appodealVersion: String?
    public var appodealNetworks: [String]
    /// Already masked with `DebugMask.secret`.
    public var appodealKeyMasked: String
    /// The app's SDK config (ТЗ 4.4); nil when there is none.
    public var appConfig: AppConfig?
    /// Where it came from: сервер, кеш or сборка.
    public var appConfigSource: String?
    public var appConfigLoadedAt: Date?
    /// The random install id the SDK sends as device_id, to add the device as a test device.
    public var deviceId: String?
    /// The viewer's country the server named last: it picks the chain.
    public var geo: String?
    /// Networks asked without Appodeal whose adapters are in the build (`EventSource`).
    public var adapters: [String]

    public init(sdkVersion: String, platform: String, initialized: Bool, appId: String? = nil, endpointHost: String? = nil,
                bundleId: String? = nil, issuedAt: Int64? = nil, expiresAt: Int64? = nil, testMode: Bool = false,
                verboseLogs: Bool = false, premium: Bool = false, gdprPresent: Bool = false, ccpaPresent: Bool = false,
                coppa: Bool = false, tcfPresent: Bool = false, advertisingIdAllowed: Bool = false, appodealPresent: Bool = false,
                appodealInitialized: Bool = false, appodealVersion: String? = nil, appodealNetworks: [String] = [],
                appodealKeyMasked: String = "—", appConfig: AppConfig? = nil, appConfigSource: String? = nil,
                appConfigLoadedAt: Date? = nil, deviceId: String? = nil, geo: String? = nil,
                adapters: [String] = [], startupMs: Int? = nil) {
        self.startupMs = startupMs
        self.sdkVersion = sdkVersion
        self.platform = platform
        self.initialized = initialized
        self.appId = appId
        self.endpointHost = endpointHost
        self.bundleId = bundleId
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.testMode = testMode
        self.verboseLogs = verboseLogs
        self.premium = premium
        self.gdprPresent = gdprPresent
        self.ccpaPresent = ccpaPresent
        self.coppa = coppa
        self.tcfPresent = tcfPresent
        self.advertisingIdAllowed = advertisingIdAllowed
        self.appodealPresent = appodealPresent
        self.appodealInitialized = appodealInitialized
        self.appodealVersion = appodealVersion
        self.appodealNetworks = appodealNetworks
        self.appodealKeyMasked = appodealKeyMasked
        self.appConfig = appConfig
        self.appConfigSource = appConfigSource
        self.appConfigLoadedAt = appConfigLoadedAt
        self.deviceId = deviceId
        self.geo = geo
        self.adapters = adapters
    }
}

/// The debug panel's content (ТЗ 10.2) as plain text rows: shown as is and copied as is.
public struct DebugReport: Equatable {
    public struct Row: Equatable {
        public let label: String
        public let value: String

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    public struct Section: Equatable {
        public let title: String
        public let rows: [Row]

        public init(title: String, rows: [Row]) {
            self.title = title
            self.rows = rows
        }
    }

    public static let title = "SDK Ads — отладка"
    public static let notRequested = "Ещё не запрашивалось"

    public let sections: [Section]

    public init(sections: [Section]) {
        self.sections = sections
    }

    public static func build(config: DebugConfig, placements: [DebugPlacement], events: [DebugEvent], timeZone: TimeZone = .current) -> DebugReport {
        let time = Formatter(timeZone: timeZone)
        return DebugReport(sections: [
            Section(title: "Конфиг", rows: configRows(config, time)),
            Section(title: "Места показа", rows: placements.isEmpty
                ? [Row(label: "—", value: "Плейсменты ещё не объявлены и не запрашивались")]
                : placements.map { placementRow($0, config: config, time) }),
            Section(title: "Последние события", rows: events.isEmpty
                ? [Row(label: "—", value: "Событий пока нет")]
                : events.map { eventRow($0, time) }),
        ])
    }

    /// The whole panel as plain text, for the clipboard.
    public func text() -> String {
        var lines = [Self.title]
        for section in sections {
            lines.append("")
            lines.append("== \(section.title) ==")
            for row in section.rows {
                let value = row.value.replacingOccurrences(of: "\n", with: "\n    ")
                lines.append(row.value.contains("\n") ? "\(row.label):\n    \(value)" : "\(row.label): \(value)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func configRows(_ config: DebugConfig, _ time: Formatter) -> [Row] {
        func yes(_ value: Bool) -> String { value ? "да" : "нет" }
        func present(_ value: Bool) -> String { value ? "есть" : "нет" }
        let notLoaded = config.initialized ? "конфиг ещё не загружен" : "SDK не инициализирован"
        return [
            Row(label: "Версия SDK", value: config.sdkVersion),
            Row(label: "Платформа", value: config.platform),
            Row(label: "Инициализация SDK", value: config.startupMs.map(StartupBudget.text) ?? "—"),
            Row(label: "App ID (pid)", value: config.appId ?? notLoaded),
            Row(label: "API endpoint", value: config.endpointHost ?? notLoaded),
            Row(label: "Bundle ID", value: config.bundleId ?? "—"),
            Row(label: "Конфиг выдан", value: config.issuedAt.map(time.dateTime) ?? notLoaded),
            Row(label: "Конфиг действует до", value: config.expiresAt.map(time.dateTime) ?? notLoaded),
            Row(label: "Тестовый режим", value: yes(config.testMode)),
            Row(label: "Подробные логи", value: yes(config.verboseLogs)),
            Row(label: "Подписчик (premium)", value: yes(config.premium)),
            Row(label: "Согласие GDPR", value: present(config.gdprPresent)),
            Row(label: "Согласие CCPA", value: present(config.ccpaPresent)),
            Row(label: "COPPA (детская аудитория)", value: yes(config.coppa)),
            Row(label: "IAB TCF", value: present(config.tcfPresent)),
            Row(label: "Рекламный ID разрешён", value: yes(config.advertisingIdAllowed)),
            Row(label: "Appodeal в приложении", value: yes(config.appodealPresent)),
            Row(label: "Appodeal инициализирован", value: yes(config.appodealInitialized)),
            Row(label: "Версия Appodeal", value: config.appodealVersion ?? "—"),
            Row(label: "Сети Appodeal", value: config.appodealNetworks.isEmpty ? "—" : config.appodealNetworks.joined(separator: ", ")),
            Row(label: "Сети напрямую", value: config.adapters.isEmpty ? "нет" : config.adapters.map { EventSource(rawValue: $0)?.title ?? $0 }.joined(separator: ", ")),
            Row(label: "Ключ Appodeal", value: config.appodealKeyMasked),
            Row(label: "Версия конфига", value: config.appConfig.map { "\($0.version)" + ($0.draft ? " (черновик)" : "") } ?? "нет"),
            Row(label: "Конфиг загружен", value: loadedText(config, time)),
            Row(label: "Обновление (TTL)", value: config.appConfig.map { ttlText($0.ttl) } ?? "—"),
            Row(label: "Вся реклама", value: config.appConfig?.kill == true ? "выключена выключателем" : "включена"),
            Row(label: "Сломавшаяся сеть", value: config.appConfig?.breaker.map { "пауза \($0.pauseMs / 60_000) мин после ошибок подряд: \($0.errors)" } ?? "не пропускаем"),
            Row(label: "ID устройства", value: config.deviceId ?? "—"),
            Row(label: "Страна", value: config.geo ?? "ещё не известна"),
        ]
    }

    private static func loadedText(_ config: DebugConfig, _ time: Formatter) -> String {
        guard config.appConfig != nil, let source = config.appConfigSource else { return "нет" }
        return config.appConfigLoadedAt.map { "\(time.dateTime($0)) (\(source))" } ?? source
    }

    private static func ttlText(_ seconds: Int) -> String {
        seconds % 60 == 0 ? "\(seconds / 60) мин" : "\(seconds) с"
    }

    private static func placementRow(_ placement: DebugPlacement, config: DebugConfig, _ time: Formatter) -> Row {
        var lines = ["Формат: \(placement.format ?? "неизвестен")"]
        if let chainText = chainText(placement, config: config) { lines.append("Цепочка: " + chainText) }
        guard let request = placement.lastRequest else {
            lines.append(notRequested)
            return Row(label: placement.key, value: lines.joined(separator: "\n"))
        }
        lines.append("Последний запрос: " + time.dateTime(request.at))
        lines.append("Решение: " + decisionText(request))
        if !request.attempts.isEmpty {
            lines.append("Попытки: " + request.attempts.map(attemptText).joined(separator: "; "))
        }
        return Row(label: placement.key, value: lines.joined(separator: "\n"))
    }

    /// What the SDK config says first: off or missing there, the chain does not run.
    private static func chainText(_ placement: DebugPlacement, config: DebugConfig) -> String? {
        if let appConfig = config.appConfig {
            if appConfig.kill { return "вся реклама выключена выключателем" }
            guard let entry = appConfig.placements[placement.key] else { return "нет в опубликованном конфиге" }
            if !entry.on { return "выключено в конфиге" }
            // A feed's rows have no room for the networks' ads.
            if placement.chain != .feed, let chain = entry.chain {
                return DebugChain.text(steps: chain.steps(for: config.geo), appodealPresent: config.appodealPresent, premium: config.premium, adapters: config.adapters)
            }
        }
        return placement.chain?.text(appodealPresent: config.appodealPresent, premium: config.premium)
    }

    private static func decisionText(_ request: DebugRequest) -> String {
        var text: String
        switch request.decision {
        case "house": text = "SDK Ads (house)"
        case "network":
            // A network asked directly tells at once that it took the slot; Appodeal only with its impression.
            let taker = request.attempts.last { $0.result == SourceResult.fill.rawValue && $0.source != EventSource.sdkads.rawValue }?.source
            text = "\(taker.map { EventSource(rawValue: $0)?.title ?? $0 } ?? EventSource.appodeal.title) (network)"
        default: text = "нет показа"
        }
        if let reason = request.noFillReason { text += ", причина: \(reason)" }
        if !request.fromServer { text += " — без ответа сервера" }
        return text
    }

    private static func attemptText(_ attempt: DebugAttempt) -> String {
        let latency = attempt.latencyMs.map { ", \($0) мс" } ?? ""
        return "\(attempt.source) — \(attempt.result)\(latency)"
    }

    private static func eventRow(_ event: DebugEvent, _ time: Formatter) -> Row {
        let details = [event.placement, event.source, event.result].compactMap { $0 }
        return Row(label: "\(time.clock(event.at)) \(event.kind)", value: details.isEmpty ? "—" : details.joined(separator: " · "))
    }

    private struct Formatter {
        let full: DateFormatter
        let short: DateFormatter

        init(timeZone: TimeZone) {
            full = Self.make("yyyy-MM-dd HH:mm:ss", timeZone)
            short = Self.make("HH:mm:ss", timeZone)
        }

        func dateTime(_ date: Date) -> String { full.string(from: date) }
        func dateTime(_ seconds: Int64) -> String { full.string(from: Date(timeIntervalSince1970: TimeInterval(seconds))) }
        func clock(_ date: Date) -> String { short.string(from: date) }

        private static func make(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            return formatter
        }
    }
}

/// ТЗ 10.2: initialization adds no more than `ms` to the app's start.
public enum StartupBudget {
    public static let ms = 50

    /// Whole milliseconds, rounded up: a start under one millisecond reads as 1.
    public static func millis(nanos: UInt64) -> Int {
        Int(min((nanos + 999_999) / 1_000_000, UInt64(Int32.max)))
    }

    public static func exceeded(_ spentMs: Int) -> Bool { spentMs > ms }

    /// The row of the debug panel.
    public static func text(_ spentMs: Int) -> String {
        exceeded(spentMs) ? "\(spentMs) мс, это больше допустимых \(ms) мс" : "\(spentMs) мс (допустимо до \(ms) мс)"
    }
}
