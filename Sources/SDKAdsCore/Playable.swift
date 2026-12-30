import Foundation

/// What a rewarded game gives in the app: `amount` of `type` ("coins"); an empty `type` is "a reward".
public struct PlayableReward: Equatable {
    public let policyId: String
    public let type: String
    public let amount: Int
}

/// One condition of the goal: an event of the game and how far or how often it must have come.
public struct PlayableCondition: Equatable {
    public let on: String
    public let level: Int64?
    public let count: Int64?
    public let seconds: Int64?
    public let value: Int64?
}

/// An event and what follows it. The rule of the goal has `conditions`: all of them must be met, or any one.
public struct PlayableRule: Equatable {
    public let on: String
    public let conditions: [PlayableCondition]
    public let all: Bool
    public let actions: [String]

    var isGoal: Bool { actions.contains("MARK_COMPLETE") }
    var givesReward: Bool { actions.contains("GRANT_REWARD") }
}

/// The rules of one show of an interactive ad (ТЗ playable 6.2), signed by the server.
public struct PlayableSpec: Equatable {
    public let deliveryId: String
    public let revisionId: String
    public let gameUrl: String
    public internal(set) var events: Set<String>
    /// The most important first.
    public internal(set) var rules: [PlayableRule]
    public let maxDurationMs: Int64
    public let clickUrl: String
    public let clickDomains: Set<String>
    /// nil in an ordinary full-screen ad: the game is only played, and the ad can be closed after `closeAfterMs`.
    public let reward: PlayableReward?
    public internal(set) var closeAfterMs: Int64
    public let texts: [String: String]
    public let maxSignals: Int
    public let signalsPerSecond: Int
    public let interactionGapMs: Int64
}

public enum PlayableSpecVerifier {
    static let domain = Data("sdkads-playable-v1\n".utf8)
    private static let maxBytes = 65_536
    /// 2: several conditions of the goal and events of the game's own. 3: a game without a reward.
    private static let versions: ClosedRange<Int64> = 1...3
    private static let actions: Set<String> = ["LOG_EVENT", "MARK_COMPLETE", "GRANT_REWARD", "CLOSE_AD", "OPEN_URL"]
    private static let goals: Set<String> = [PlayableEngine.levelComplete, "game_complete", PlayableEngine.interaction, PlayableEngine.visibleTime]
    private static let goal = "goal"

    /// The spec in the signed `envelope`, or nil when it is not ours, is for another show or cannot be followed.
    public static func verify(envelope: Data, publicKey: String, deliveryId: String) -> PlayableSpec? {
        guard envelope.count <= maxBytes,
              let fields = (try? JSONSerialization.jsonObject(with: envelope)) as? [String: Any],
              fields["alg"] as? String == "Ed25519",
              let raw = (fields["cfg"] as? String).flatMap(Base64Url.decode),
              let signature = (fields["sig"] as? String).flatMap(Base64Url.decode),
              let key = Base64Url.decode(publicKey.trimmed),
              Ed25519.verify(publicKey: key, message: domain + raw, signature: signature),
              let payload = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              let spec = parse(payload), spec.deliveryId == deliveryId else { return nil }
        return spec
    }

    private static func parse(_ p: [String: Any]) -> PlayableSpec? {
        guard let version = PlayableNumber.integer(p["v"]), versions.contains(version),
              let deliveryId = p["delivery_id"] as? String, let revisionId = p["revision_id"] as? String,
              let gameUrl = p["game_url"] as? String, let events = p["events"] as? [String],
              let rules = (p["rules"] as? [[String: Any]]).flatMap(rules),
              let maxDuration = PlayableNumber.integer(p["max_duration_ms"]), (1_000...600_000).contains(maxDuration),
              let clickUrl = p["click_url"] as? String, let clickDomains = p["click_domains"] as? [String],
              let texts = p["texts"] as? [String: String], let limits = p["limits"] as? [String: Any],
              let maxSignals = PlayableNumber.integer(limits["signals"]), let perSecond = PlayableNumber.integer(limits["per_second"]),
              let gap = PlayableNumber.integer(limits["interaction_gap_ms"]) else { return nil }
        var reward: PlayableReward?
        var closeAfter: Int64 = 0
        if let promised = p["reward"] {
            guard let promised = promised as? [String: Any], let policyId = promised["policy_id"] as? String,
                  let type = promised["type"] as? String, let amount = PlayableNumber.integer(promised["amount"]) else { return nil }
            reward = PlayableReward(policyId: policyId, type: type, amount: Int(amount))
        } else {
            guard let wait = PlayableNumber.integer(p["close_after_ms"]), (0...60_000).contains(wait) else { return nil }
            closeAfter = wait
        }
        // No goal, a reward that is not promised or not given, or no way to end the ad: not something to show.
        let goals = rules.filter(\.isGoal)
        guard goals.count == 1, !goals[0].conditions.isEmpty, rules.filter(\.givesReward) == (reward == nil ? [] : goals),
              rules.contains(where: { $0.on == PlayableEngine.timeout }) else { return nil }
        return PlayableSpec(
            deliveryId: deliveryId, revisionId: revisionId, gameUrl: gameUrl, events: Set(events), rules: rules, maxDurationMs: maxDuration,
            clickUrl: clickUrl, clickDomains: Set(clickDomains), reward: reward, closeAfterMs: closeAfter,
            texts: texts, maxSignals: Int(maxSignals), signalsPerSecond: Int(perSecond), interactionGapMs: gap
        )
    }

    static func rules(_ raw: [[String: Any]]) -> [PlayableRule]? {
        var found: [PlayableRule] = []
        for item in raw {
            guard let on = item["on"] as? String, let list = item["actions"] as? [String], actions.isSuperset(of: list) else { return nil }
            let raw = on == goal ? item["conditions"] as? [[String: Any]] : goals.contains(on) ? [item] : []
            guard let raw else { return nil }
            let conditions = raw.compactMap(condition)
            let match = on == goal ? item["match"] as? String : "all"
            guard conditions.count == raw.count, match == "all" || match == "any" else { return nil }
            found.append(PlayableRule(on: on, conditions: conditions, all: match == "all", actions: list))
        }
        return found
    }

    private static func condition(_ raw: [String: Any]) -> PlayableCondition? {
        // A condition this SDK does not know would never be met, or be met for nothing.
        guard let on = raw["on"] as? String, goals.contains(on) || on.hasPrefix(PlayableEngine.custom), let limits = raw["where"] as? [String: Any] else { return nil }
        return PlayableCondition(
            on: on, level: PlayableNumber.integer(limits["level_gte"]), count: PlayableNumber.integer(limits["count_gte"]),
            seconds: PlayableNumber.integer(limits["seconds_gte"]), value: PlayableNumber.integer(limits["value_gte"])
        )
    }
}

/// Numbers of a parsed JSON; true and false are no numbers.
enum PlayableNumber {
    static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    static func integer(_ value: Any?) -> Int64? {
        guard let number = double(value), abs(number) <= 9_007_199_254_740_991, number == number.rounded(.towardZero) else { return nil }
        return Int64(number)
    }
}

/// The answer to an event: `reason` says why nothing followed.
public struct PlayableDecision: Equatable {
    public let accepted: Bool
    public let actions: [String]
    public let reason: String?

    static func refused(_ reason: String) -> PlayableDecision {
        PlayableDecision(accepted: false, actions: [], reason: reason)
    }
}

/// An event for the log of the show, as the server takes it.
public struct PlayableSignal {
    public let eventId: String
    public let seq: Int
    public let fromGame: Bool
    public let name: String
    /// Whole numbers and strings.
    public let payload: [String: Any]
    public let visibleMs: Int64
    public let reason: String?
}

/// One show of an interactive ad (ТЗ playable 5 to 7): checks what the game reports, counts the time on
/// screen and tells what follows. Holds no view and starts no timer: the caller passes a monotonic
/// time in ms and calls `tick` now and then. One thread. The same cases as the server and Android:
/// sdk/playable-cases.json.
public final class PlayableEngine {
    public static let levelComplete = "level_complete"
    public static let interaction = "interaction"
    public static let ctaClick = "cta_click"
    public static let visibleTime = "visible_time"
    public static let timeout = "timeout"
    static let custom = "custom:"
    static let ruleNotMet = "rule_not_met"
    private static let order = ["MARK_COMPLETE", "GRANT_REWARD", "OPEN_URL", "CLOSE_AD"]
    private static let mostValue: Double = 1_000_000_000
    private static let clickAfterTouchMs: Int64 = 2_000
    private static let maxRefusalsLogged = 60
    private static let gameGoals: Set<String> = [levelComplete, "game_complete", interaction]
    private static let numbers: [(key: String, most: Double)] = [("level", 10_000), ("percent", 100), ("score", 1_000_000_000)]
    private static let idCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")

    private let spec: PlayableSpec
    private let log: (PlayableSignal) -> Void
    private var shown = false
    private var runningSince: Int64?
    private var countedMs: Int64 = 0
    private var touchedAt: Int64?
    private var seen = Set<String>()
    private var seq = 0
    private var signals = 0
    private var refusalsLogged = 0
    private var second: Int64 = -1
    private var inSecond = 0
    private var interactions: Int64 = 0
    private var interactionAt: Int64?
    private var levels = Set<Int64>()
    private var counts: [String: Int64] = [:]
    private let goal: PlayableRule?
    private var timeCame = false

    /// The condition of the goal has been met.
    public private(set) var goalReached = false
    /// The ad is over: nothing the game says counts any more.
    public private(set) var ended = false

    public init(spec: PlayableSpec, log: @escaping (PlayableSignal) -> Void = { _ in }) {
        self.spec = spec
        goal = spec.rules.first(where: \.isGoal)
        self.log = log
    }

    /// The time the ad has been on screen.
    public func visibleMs(_ now: Int64) -> Int64 {
        countedMs + (runningSince.map { max(now - $0, 0) } ?? 0)
    }

    public func secondsLeft(_ now: Int64) -> Int {
        seconds(to: spec.maxDurationMs, now)
    }

    /// How long the player still has to wait before the ad can be closed; 0, not at all.
    public func secondsToClose(_ now: Int64) -> Int {
        seconds(to: spec.closeAfterMs, now)
    }

    private func seconds(to ms: Int64, _ now: Int64) -> Int {
        Int((max(ms - visibleMs(now), 0) + 999) / 1_000)
    }

    public func show(_ now: Int64) {
        guard !shown, !ended else { return }
        shown = true
        runningSince = now
        own("viewable", now)
    }

    public func touch(_ now: Int64) {
        touchedAt = now
    }

    /// The time stands still and the game is not heard while the ad cannot be seen.
    public func background(_ now: Int64) {
        guard shown, !ended, runningSince != nil else { return }
        countedMs = visibleMs(now)
        runningSince = nil
        own("app_background", now)
    }

    public func foreground(_ now: Int64) {
        guard shown, !ended, runningSince == nil else { return }
        runningSince = now
        own("app_foreground", now)
    }

    /// What the time on screen has brought since the last call: `visibleTime`, `timeout`.
    public func tick(_ now: Int64) -> [(event: String, decision: PlayableDecision)] {
        guard runningSince != nil, !ended else { return [] }
        var found: [(event: String, decision: PlayableDecision)] = []
        if let goal, let timed = condition(Self.visibleTime), !goalReached, !timeCame, met(timed, visibleMs(now)) {
            timeCame = true
            own(Self.visibleTime, now)
            if goalMet(visibleMs(now)) {
                goalReached = true
                found.append((Self.visibleTime, follow(goal.actions)))
            }
        }
        if let timeout = rule(Self.timeout), !ended, visibleMs(now) >= spec.maxDurationMs {
            own(Self.timeout, now)
            found.append((Self.timeout, follow(timeout.actions)))
            ended = true
        }
        return found
    }

    /// An event of the page; `trusted` when it came from the game's own frame.
    public func signal(_ now: Int64, trusted: Bool, eventId: String, name: String, payload: [String: Any], version: Int64 = 1) -> PlayableDecision {
        let clean = Self.clean(name, payload)
        let decision = decide(now, trusted, eventId, name, payload, clean, version)
        if decision.accepted {
            signals += 1
            write(eventId, fromGame: true, name, clean, now, decision.reason == Self.ruleNotMet ? nil : decision.reason)
        } else if refusalsLogged < Self.maxRefusalsLogged {
            refusalsLogged += 1
            // Under an id of its own: the game may have used this one, or something that is no id.
            write("refused_\(refusalsLogged)", fromGame: true, String(name.prefix(32)), clean, now, decision.reason)
        }
        return decision
    }

    /// The ad is closed; `reason` is one of the server's: completed, timeout, user_skip, close_request, error.
    public func close(_ now: Int64, reason: String) {
        countedMs = visibleMs(now)
        runningSince = nil
        ended = true
        own("ad_closed", now, ["reason": reason])
    }

    public func fail(_ now: Int64, code: String) {
        ended = true
        own("error", now, ["code": code])
    }

    /// What the campaign answers to the event besides the goal.
    private func rule(_ event: String) -> PlayableRule? {
        spec.rules.first { $0.on == event && !$0.isGoal }
    }

    private func condition(_ event: String) -> PlayableCondition? {
        goal?.conditions.first { $0.on == event }
    }

    private func goalMet(_ visibleMs: Int64) -> Bool {
        guard let goal else { return false }
        return goal.all ? goal.conditions.allSatisfy { met($0, visibleMs) } : goal.conditions.contains { met($0, visibleMs) }
    }

    private func met(_ part: PlayableCondition, _ visibleMs: Int64) -> Bool {
        switch part.on {
        case Self.levelComplete: return levels.contains { $0 >= (part.level ?? 1) }
        case Self.interaction: return interactions >= (part.count ?? 1)
        case Self.visibleTime: return visibleMs >= (part.seconds ?? 0) * 1_000
        default: return counts[part.on, default: 0] >= (part.count ?? 1)
        }
    }

    private func decide(_ now: Int64, _ trusted: Bool, _ eventId: String, _ name: String, _ payload: [String: Any], _ clean: [String: Any], _ version: Int64) -> PlayableDecision {
        guard trusted else { return .refused("invalid_origin") }
        if seen.contains(eventId) { return .refused("duplicate") }
        guard runningSince != nil, !ended else { return .refused("invalid_state") }
        guard version == 1, (1...64).contains(eventId.count), eventId.allSatisfy(Self.idCharacters.contains) else { return .refused("bad_message") }
        guard spec.events.contains(name) else { return .refused("unknown_event") }
        if now / 1_000 != second {
            second = now / 1_000
            inSecond = 0
        }
        inSecond += 1
        if inSecond > spec.signalsPerSecond || signals >= spec.maxSignals { return .refused("too_fast") }
        seen.insert(eventId)
        if name == Self.ctaClick || rule(name)?.actions.contains("OPEN_URL") == true {
            guard let touchedAt, now - touchedAt <= Self.clickAfterTouchMs else { return .refused("no_user_gesture") }
        }
        if name == Self.ctaClick, let url = payload["url"], !(url is NSNull), !allowedLink(url) { return .refused("denied_domain") }
        if Self.gameGoals.contains(name) || condition(name) != nil, touchedAt == nil { return .refused("no_user_gesture") }
        return judge(name, clean, visibleMs(now))
    }

    private func judge(_ name: String, _ payload: [String: Any], _ visibleMs: Int64) -> PlayableDecision {
        if name == Self.interaction {
            if let interactionAt, visibleMs - interactionAt < spec.interactionGapMs { return .refused("too_fast") }
            interactions += 1
            interactionAt = visibleMs
        }
        if name == Self.levelComplete, !levels.insert(payload["level"] as? Int64 ?? 0).inserted { return .refused("duplicate") }
        let part = condition(name)
        if let part, payload["value"] as? Int64 ?? 0 >= part.value ?? 0 { counts[name, default: 0] += 1 }
        let reached = part != nil && !goalReached && goalMet(visibleMs)
        if reached { goalReached = true }
        let own = rule(name)
        if part != nil, !goalReached, own == nil { return PlayableDecision(accepted: true, actions: [], reason: Self.ruleNotMet) }
        return follow((reached ? goal?.actions ?? [] : []) + (own?.actions ?? []))
    }

    private func follow(_ actions: [String]) -> PlayableDecision {
        if actions.contains("CLOSE_AD") { ended = true }
        return PlayableDecision(accepted: true, actions: Self.order.filter(actions.contains), reason: nil)
    }

    private func allowedLink(_ value: Any) -> Bool {
        guard let text = value as? String, let link = URLComponents(string: text), let scheme = link.scheme?.lowercased(),
              scheme == "https" || scheme == "http", link.user == nil, link.password == nil, let host = link.host?.lowercased() else { return false }
        return spec.clickDomains.contains(host)
    }

    private func own(_ name: String, _ now: Int64, _ payload: [String: Any] = [:]) {
        write("sdk_\(seq + 1)", fromGame: false, name, payload, now, nil)
    }

    private func write(_ id: String, fromGame: Bool, _ name: String, _ payload: [String: Any], _ now: Int64, _ reason: String?) {
        seq += 1
        log(PlayableSignal(eventId: id, seq: seq, fromGame: fromGame, name: name, payload: payload, visibleMs: visibleMs(now), reason: reason))
    }

    /// The known numbers of an event and the site of a link: nothing else a game says is kept.
    static func clean(_ name: String, _ payload: [String: Any]) -> [String: Any] {
        var kept: [String: Any] = [:]
        for (key, most) in numbers {
            if let value = PlayableNumber.double(payload[key]), (0...most).contains(value) { kept[key] = Int64(value) }
        }
        if name.hasPrefix(custom), let value = PlayableNumber.double(payload["value"]), (0...mostValue).contains(value) { kept["value"] = Int64(value) }
        if name == ctaClick, let text = payload["url"] as? String, let host = URLComponents(string: text)?.host?.lowercased(), !host.isEmpty, host.count <= 253 {
            kept["host"] = host
        }
        return kept
    }
}
